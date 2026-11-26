# k8s_auth e2e tests on upstream Kubernetes (kind)

Story: TRACING-7065 (epic TRACING-6994). Date: 2026-12-02. Status: approved by the user on 2026-12-02 and implemented in collector PR 382 (draft, on top of PR 381).

Related: [the extension design](2026-11-26-identity-aware-ingestion-k8s-auth-design.md) (workspace PR 79), `.ai/spec/what/identity-aware-ingestion.md` rules 24 to 27.

## Intent

Everything measured for `k8s_auth` so far ran on OpenShift. These tests show that the extension works on plain Kubernetes, and they are written the way contrib tests its Kubernetes components, so that they can go along with the donation.

## Goals

1. Go e2e tests in `extension/k8sauthextension` that run on kind and follow contrib's e2e pattern.
2. Cover every case the story names (table below).
3. Pass on the Kubernetes versions of contrib's e2e matrix: v1.34.0 and v1.35.0.
4. Receiver TLS with certificates that the test makes itself.
5. A documented manual run, so that the tests can be run before a release without CI.

## Non-goals

- No CI job. The final report lists the options with their cost and a recommendation.
- No operator. The collectors are plain Deployments, as in contrib's tests.
- Cases the story does not name: routing, forwarding and token passthrough, a missing or repeated destination header, the rate limit, API server outage. The OpenShift chainsaw tests (QE PR 180) and the unit tests cover them.
- No change to the extension's code.

## Anti-goals

- A test that passes when the gateway rejected for the wrong reason (a TLS or DNS fault must not look like "rejected").
- A "nothing arrived" check that also passes when nothing was sent.
- A weaker goroutine leak check for the unit tests, unless you agree to it.
- Any change to the product binary or to the `_build` module files.

## Constraints

- The branch starts from the PR 381 commit (`637704a` when this was written; the PR was amended to `f05205d` on 2026-12-02, with no change to Go code, and the branch was moved onto it). Nothing is committed or pushed without your word.
- The collector under test is the product-like image built from that commit. Core PR 16518 is still open, so over HTTP every rejection is 401 (spec rule 14).
- The extension's package has a generated `TestMain` with a goroutine leak check. It also runs when the `e2e` tag is set.
- On the Mac the runtime is rootless Podman. kind works on it as it is; images are loaded with `kind load image-archive` and keep the `localhost/...` name.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| 1 | The Go test sends OTLP itself through a port-forward, with tokens from the TokenRequest API. | Exact code per case, fast, one image. No sender collector in a pod. Adds 4 lines to `_build/go.sum`. |
| 2 | **Sender pods:** `telemetrygen` sends to a sender collector with `bearertokenauth`, which sends to the gateway. | Closest to a real deployment and to the OpenShift tests. Rejections are read from the sender collector's log. Slower. Needs the `telemetrygen` image. |
| 3 | Approach 1 plus one sender pod for one accepted case. | Covers both, at the cost of two harnesses. |

**Picked by you on 2026-12-02: approach 2, sender pods.**

## Design

### Layout (contrib's pattern)

- `extension/k8sauthextension/e2e_test.go`, build tag `e2e`, in the extension's own package. Contrib's workflow runs `cd <component>; go test -v --tags=e2e`, which only runs that package.
- Manifests as templates under `extension/k8sauthextension/testdata/e2e/`:
  - `authentication/` with `namespace.yaml`, `holder/`, `gateway/`, `sender/`
  - `authorization/` with `namespaces.yaml`, `rbac/`, `gateway/`, `sender/`
- Helpers from contrib's public module `pkg/xk8stest` at `v0.163.0` (create and delete objects, start a collector and wait for it, host address).
- The gateway exports what it accepted to an OTLP receiver that the test starts on the host (port 4317), as contrib's tests do.
- `extension/k8sauthextension/testdata/e2e/README.md` describes the manual run.

### What runs in the cluster

Two tests, each in its own namespaces. Every name carries a test ID, so a second run never meets leftovers of the first.

- **Gateway:** one Deployment of the image under test. OTLP receivers with TLS and `k8s_auth`, gRPC and HTTP. A `resource` processor copies every identity attribute to a resource attribute `auth.<name>` (`from_context`). An `otlp` exporter sends to the test on the host. Its service account is bound to `system:auth-delegator`.
- **Sender:** one Deployment with two containers: the same collector image with `bearertokenauth`, and `telemetrygen` as a sidecar that sends one trace per second to it. The sender has one exporter per case, each in its own pipeline, and each pipeline stamps `e2e.case=<case>` on the data. Log sampling is off and the log is JSON.
- **Holder (authentication test only):** a pod of the `pause` image whose token is used after it is deleted.

### Cases

`TestE2EAuthentication` (gateway: `k8s_auth` with `cache::ttl: 5s`, and `k8s_auth/audience` with one audience on a second pair of ports):

| Case | Token | Expected |
|---|---|---|
| Valid token, gRPC and HTTP | The sender pod's own token | Accepted, identity attributes present |
| Token for the gateway's audience, gRPC and HTTP, on the audience receivers | Projected token with that audience | Accepted |
| No token, gRPC and HTTP | none | `Unauthenticated` / 401, "authentication failed" |
| Invalid token, gRPC and HTTP | a fixed string that is no token | same |
| Token for another audience, both directions, gRPC and HTTP | audience token on the default receivers, default token on the audience receivers | same |
| Token of a deleted pod, gRPC | token bound to the holder pod | Accepted while the pod runs, `Unauthenticated` after it is deleted |

`TestE2EAuthorization` (gateway: `k8s_auth/fixed` with a fixed namespace, `k8s_auth/tenant` with `namespace_from_header: x-tenant`, and plain `k8s_auth`). The sender manifests are used twice, for two service accounts: `allowed` has a RoleBinding in the namespace `team-a`, `denied` has none.

| Case | Sender | Expected |
|---|---|---|
| Fixed destination, gRPC and HTTP | allowed | Accepted |
| Fixed destination, gRPC and HTTP | denied | `PermissionDenied` / 401, "access denied" |
| Header `x-tenant: team-a`, gRPC and HTTP | allowed | Accepted, `auth.authorized.namespace` is `team-a` |
| Header `x-tenant: team-b`, gRPC and HTTP | allowed | `PermissionDenied` / 401, "access denied" |
| Header `x-tenant: team-a`, gRPC | denied | `PermissionDenied`, "access denied" |
| Authentication only, gRPC | denied | Accepted (the token is good; only the access check says no) |

The access check asks for `create` on `traces` in the API group `telemetry.opentelemetry.io`, as the OpenShift test does. No such resource has to exist.

### How a result is read

- **Accepted:** a span with that `e2e.case` arrives at the test's receiver. Its resource attributes are compared with the Kubernetes API: `auth.subject`, `auth.membership` (holds `system:serviceaccounts`; found during the work: the `resource` processor delivers the group list as one text joined by `;`, not as a list), `auth.uid`, `auth.k8s.namespace.name`, `auth.k8s.serviceaccount.name`, `auth.k8s.pod.name`, `auth.k8s.pod.uid`, `auth.k8s.node.name`.
- **Rejected:** two checks, both needed.
  1. The sender collector's log has a line "Exporting failed. Dropping data." for that exporter, and its error holds the expected code and the extension's fixed text. For gRPC that is `code = Unauthenticated desc = authentication failed` (or `PermissionDenied` and `access denied`); for HTTP it is `HTTP Status Code 401, Message=...`. Matching exporter, code and text together means a TLS or DNS fault cannot pass as a rejection.
  2. No span with that `e2e.case` is at the test's receiver at the end of the test. This is only checked after the accepted cases of the same sender pod have arrived, so the sender was sending the whole time.

### Deleted pod case

Pods alone cannot send the token of a pod that is gone, so this is how it works:

1. The test creates the holder pod and asks the TokenRequest API for a token bound to it. This is the same API call the kubelet makes for a pod's own token.
2. The token goes into a Secret that the sender mounts; a `bearertokenauth` instance reads it and one exporter sends with it.
3. While the holder runs: the case arrives at the test, and `auth.k8s.pod.name` is the holder's name. The sender log has no rejection for that exporter.
4. The test deletes the holder and waits up to 60 seconds for the rejection line (`Unauthenticated`).

Measured on kind: the API server keeps an accepted token for 10 seconds (`TokenSuccessCacheTTL`), so the rejection comes at the latest about 10 seconds plus `ttl` after the delete. The test never prints the token.

### TLS

The test makes a CA and a server certificate in Go (ECDSA P-256, start time one hour back, names of the gateway Service). The gateway gets the certificate and key in a Secret, the senders get the CA in a ConfigMap and verify the gateway with it. Nothing comes from OpenShift.

### Settings

| Variable | Default | Use |
|---|---|---|
| `K8SAUTH_E2E_KUBECONFIG` | `/tmp/kube-config-otelcol-e2e-testing` (contrib's path) | Cluster to test on |
| `K8SAUTH_E2E_IMAGE` | `otelcontribcol:latest` (contrib's name) | Collector image; with Podman it is `localhost/...` |
| `K8SAUTH_E2E_HOST` | from `xk8stest.HostEndpoint` | Address of the test as seen from a pod |

The plain `KUBECONFIG` variable is not used on purpose: the test creates cluster-wide RBAC, and must not land on a real cluster by accident.

### Dependencies

The extension's `go.mod` gets the test dependencies (`pkg/xk8stest`, `otlpreceiver`, `consumertest`, `receivertest`, `uuid`), as contrib's components have them. Checked in a scratch copy: after `go mod tidy`, `_build/go.mod` and `_build/go.sum` do not change. After the work: the collector binary built with the change is identical to the one built without it, and `make fips-check` reports no error (collector PR 382).

### Cleanup

Every object is removed at the end of a test, also when it failed: the namespaces (which takes their content with them) and, one by one, the cluster-wide objects (the two bindings to `system:auth-delegator`, the ClusterRole).

## My calls (not discussed, say if you want another way)

1. **Two tests**, authentication and authorization, mirroring the two OpenShift tests.
2. **`telemetrygen` as a sidecar** of the sender, not as its own Deployment. It keeps the sender manifests reusable for two service accounts.
3. **The deleted pod's token comes from the TokenRequest API**, not from reading a file inside the pod. Reading it needs a shell in the pod and the port-forward dependency (the 4 `go.sum` lines).
4. **Over HTTP the tests expect 401** with the extension's text, as the product behaves today. When the core fix reaches the product, these lines change to 403.
5. **Leak check:** the e2e tests close what they open, so the generated `TestMain` stays as it is. If that proves impossible with the Kubernetes client, I stop and ask before adding ignore entries to `metadata.yaml`, because they would also loosen the unit tests' check.
6. **Image names in the manifests** are template values with contrib's names as defaults, so the manifests need no edit at donation.
7. **The `telemetrygen` image is pinned** to the release that matches the collector (v0.163.0), not `latest`.

## How I will check the work

- First a thin slice on the cluster that already exists: one accepted and one rejected case over gRPC, with the leak check passing. The sender here is the distro image, so the exact log line is proven before the rest is written.
- Full run on kind v1.34.0 and v1.35.0, one cluster at a time, with contrib's kind config.
- Wrong expectations on purpose (a rejected case expected as accepted, a wrong pod name, a wrong code): each must fail.
- `go vet` with the `e2e` tag, the unit tests without the tag, `make build` and `make fips-check`.
- A code review at high effort and one reviewer with a fresh context, repeated after fixes.

## Left to the builder

- Port numbers, object names, helper function names.
- The exact JSON fields of the sender's log line (found in the thin slice).
- The wording of the README.
