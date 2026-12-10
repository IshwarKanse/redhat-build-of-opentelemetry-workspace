# k8s_auth extension in a standalone repository: design

Date: 2026-12-10. Jira: TRACING-7051 (epic TRACING-6994).

## Intent

The `k8s_auth` extension of the Red Hat build of OpenTelemetry (openshift/redhat-opentelemetry-collector PR 381, kind
e2e tests in PR 382) is to be donated to opentelemetry-collector-contrib. Contrib's `docs/new-components.md` makes the
first step hosting the component outside contrib as a Go module, where it is developed, tried and gathers feedback; its
activity there helps the case for the donation. The team's advice (internal Slack thread, 2026-12) is to follow the
same path as the mTLS authentication extension proposed in contrib issue 54125 (`michaelalang/otc-extension-mtlsauth`):
a public repository with the component and its tests, then the new-component issue, the collector Slack channel and
the Collector SIG meeting.

Success: a public repository, `github.com/IshwarKanse/otelcol-k8sauth`, that anyone can clone to build a collector with
`k8s_auth`, whose CI runs the unit tests, the linter and the kind e2e tests on every push, and that the new-component
issue in contrib can point to.

## Goals

- The extension module, its unit tests and its kind e2e tests, taken from PR 381 (head `f05205d`) and PR 382 (head
  `ddd407f`), live in the new repository and pass there.
- The repository builds a collector image with `k8s_auth` from upstream components only, with the OpenTelemetry
  Collector Builder (ocb), and the e2e tests use that image.
- GitHub Actions run the unit tests (with `-race`), golangci-lint, a check that the mdatagen output is current, and the
  kind e2e tests.
- The layout mirrors contrib (`extension/k8sauthextension`), so the donation PRs are a copy plus contrib's boilerplate.

## Non-goals

- The OpenShift-specific tests: the five chainsaw tests `tests/e2e-otel/k8sauthextension*` stay in
  openshift/distributed-tracing-qe.
- Changing the product: PR 381 and PR 382 stay as they are and the distro keeps its own copy of the code.
- The new-component issue, the Slack post and the SIG agenda item: the user writes those (contrib forbids AI-written
  issue and comment text).
- An entry in the OpenTelemetry registry, published release images, multi-arch images, a release cadence.

## Anti-goals

- The repository needing anything from Red Hat: no `registry.redhat.io` base images, no Konflux, no ART, no product
  branding or "Technology Preview" wording.
- The product depending on the personal repository (ruled out with option 2 below).
- Tests that pass without running the extension on a real cluster: the e2e job must fail, not skip, when the cluster or
  the image is missing.

## Constraints

- Apache-2.0, with contrib's file header (`// Copyright The OpenTelemetry Authors` and
  `// SPDX-License-Identifier: Apache-2.0`), which the PR 381 files already carry.
- Public repository in the user's GitHub account `IshwarKanse`. Creating it and every push need the user's OK.
- Commits are signed, carry exactly one `Assisted-by: Claude` trailer, no `Co-authored-by` or `Signed-off-by`, and no
  email in the message. This also matches contrib's rules for the later donation PRs.
- Collector dependencies at the latest core release, v0.167.0 (stable modules at the matching v1.x), with
  `pkg/xk8stest` of contrib at v0.167.0. The product copy stays on 0.163.
- GitHub-hosted runners: linux/amd64, Docker, kind available through the usual setup action.

## Approaches

1. **Standalone copy, product unchanged (chosen by the user).** The new repository holds the upstream copy; PR 381
   stays the product copy. Until the donation lands, a fix made in one copy is copied to the other by hand.
2. **One shared copy:** the distro imports the module from the new repository. Ruled out: ART's builds would pull
   product code from a personal GitHub repository, every product fix would need a tag there first, and PR 381 was
   reviewed with the code in-tree.
3. **Code and unit tests first, kind tests later.** Quicker to publish, but the kind tests are the best evidence for the
   SIG that the extension works on plain Kubernetes, and the user asked for them.

## Decided by the user

- Option 1.
- The repository lives in the user's GitHub account.

## Calls made in this design (correct any of them)

- **Name:** `otelcol-k8sauth`; module path `github.com/IshwarKanse/otelcol-k8sauth/extension/k8sauthextension`.
- **Layout:**

  ```
  LICENSE                       Apache-2.0
  README.md                     what it is, status (development), how to build and try it, the donation plan
  Makefile                      test, lint, generate, check-generated, otelcol (ocb build), image, e2e
  builder-config.yaml           ocb manifest: k8s_auth plus the components the e2e manifests and the example need
  Dockerfile                    the ocb-built binary on a small base image (distroless static or scratch)
  examples/gateway.yaml         a gateway config with k8s_auth on an OTLP receiver
  .golangci.yml                 a small config close to contrib's linters
  .github/workflows/ci.yaml     unit tests, lint, generated-code check
  .github/workflows/e2e.yaml    kind cluster, ocb image, kind load, go test -tags e2e
  extension/k8sauthextension/   the Go module: code, unit tests, e2e tests (//go:build e2e), testdata,
                                metadata.yaml, README.md, documentation.md, internal/tools (mdatagen)
  ```

  The ocb manifest includes `k8s_auth` (through a `replaces` line to the local module), the `otlp` receiver,
  the `health_check` and `bearertokenauth` extensions, the `resource` processor, and the `otlp`, `otlphttp` and `debug`
  exporters: the set the e2e manifests use, plus `debug` for the example.
- **Changes to the copied code:** module path and imports; `metadata.yaml` `github_project` to the new repository;
  README badges and issue links to the new repository; the README's Red Hat "Technology Preview" sentence removed. The
  OpenShift notes in the README (OpenShift user identities, the service CA) stay: they describe a platform the
  extension supports, not product tests.
- **e2e README:** the image section builds with `make image` (ocb) instead of `Dockerfile.art`; "There is no CI job"
  becomes a pointer to the e2e workflow. The settings, the defaults borrowed from contrib's e2e workflow and the
  "plain KUBECONFIG is not read" rule stay.
- **History:** one fresh initial commit, no history from the distro.
- **Releases:** a tag `extension/k8sauthextension/v0.1.0` once CI is green, on the user's OK, so that
  `go get` and ocb can use the module by version.
- **Jira:** tracked under TRACING-7051, whose description already names "first lives outside contrib as a Go module".
- **Keeping the copies in step:** recorded in the epic, not in the public README.

## Left to the builder

- Adapting the code to API changes between collector 0.163 and 0.167. The behaviour the tests assert does not change:
  core PR 16518 (confighttp returns 403 for a denied request) is still open on 2026-12-10, so v0.167.0 still answers
  every HTTP rejection with 401, as the copied tests and the e2e README expect. When that PR lands in a release the
  repository moves to, the HTTP authorization cases and the README change to 403 in the same commit as the bump.
- The base image of the Dockerfile, the golangci-lint version and linter set, the kind and node versions in CI (the
  e2e README names `kindest/node:v1.35.0`).
- How the e2e workflow approves the kubelet serving certificates that `serverTLSBootstrap: true` asks for (the e2e
  README has the command).
- Whether the e2e workflow also runs on pull requests or only on pushes and by hand.

## Order of work

1. Build the repository locally (worktree in the session folder), pass unit tests, lint and the generated-code check.
2. Build the ocb image and run the kind e2e tests locally (kind on Podman on the Mac works, see the kind notes).
3. Code review at high effort, fix, review again.
4. On the user's OK: create the public repository, push, watch the first CI run.
5. On the user's OK: tag `extension/k8sauthextension/v0.1.0`.
