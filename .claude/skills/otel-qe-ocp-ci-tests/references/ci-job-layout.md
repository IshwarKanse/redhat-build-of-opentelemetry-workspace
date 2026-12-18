# CI jobs of the product branch in `openshift/release`

All OpenShift CI jobs of the OpenTelemetry operator product branch `rhosdt-<version>` are in one config of the `release` repository:

```
ci-operator/config/openshift/open-telemetry-opentelemetry-operator/openshift-open-telemetry-opentelemetry-operator-rhosdt-<version>__art-build.yaml
```

The variant is `art-build`: the images are built from the ART Dockerfiles of the branch (`Dockerfile.art`, `Dockerfile.ta.art`, `bundle/openshift`). The file name carries no OpenShift version; every e2e test picks its own (`fips-check` runs without a cluster). With each new ART group the config moves to the new branch, or is copied while the previous version still has CVE or patch releases (`/otel-qe-prepare-ci`); pick the config of the branch under test.

The generated jobs are in `ci-operator/jobs/openshift/open-telemetry-opentelemetry-operator/openshift-open-telemetry-opentelemetry-operator-rhosdt-<version>-presubmits.yaml`, named `pull-ci-openshift-open-telemetry-opentelemetry-operator-rhosdt-<version>-art-build-<test>`, with the check `ci/prow/art-build-<test>` and the trigger `/test art-build-<test>`.

## What the config builds

| Pipeline image | From | Used by |
|---|---|---|
| `opentelemetry-operator-art` | `Dockerfile.art` of the PR, amd64 and arm64 | the bundle (substituted for the upstream operator image) |
| `opentelemetry-target-allocator-art` | `Dockerfile.ta.art` of the PR, amd64 and arm64 | `RELATED_IMAGE_TARGET_ALLOCATOR` |
| `opentelemetry-bundle` | `bundle/openshift` of the PR | `operator-sdk run bundle` in the `install` step |
| `obs-tests-runner` | `tests/e2e-openshift/Dockerfile` of the PR (chainsaw, oc, the repository in `/tmp/opentelemetry-operator`) | the e2e test step |
| `obs-ui-tests-runner` | `playwright-base` plus the repository in `/tmp/opentelemetry-operator` | the console UI test step |
| `opentelemetry-collector` | not built here: the base image `ci/redhat-opentelemetry-collector:<tag>`, promoted by the `rhosdt-<version>` postsubmit of `openshift/redhat-opentelemetry-collector` (the tag: "Promoting the collector image") | `RELATED_IMAGE_COLLECTOR` |

To pull one of these images locally, see `/otel-openshift-ci` (`references/images.md`): "Pipeline images" for the ones built here, "Promoted images" for the collector.

## Promoting the collector image

Each branch has its own collector tag, `rhosdt-<version>`, and the operator config of the branch reads it; the only exception is `rhosdt-0.158` (`redhat-otel-collector`), a note that goes when its configs are removed. A new operator config reads the previous branch's tag until step 8 of `/otel-qe-prepare-ci` switches it. The `rhosdt-<version>` postsubmit of `openshift/redhat-opentelemetry-collector` (`branch-ci-openshift-redhat-opentelemetry-collector-rhosdt-<version>-images`) writes it, but only on a push to the collector branch. The collector config builds amd64 and arm64, so the tag is a manifest list once that postsubmit ran after the arm64 build was added; before that, the arm64 job fails at the collector pods. To run the postsubmit without a push, trigger it through gangway with a core-ci token (`oc` logged in to `core-ci`, see `/otel-openshift-ci`; gangway's URL is in `references/logs-and-artifacts.md` of that skill, under the table). The commands take the current context when it is a core-ci one, otherwise the only core-ci context; when there is none or there are several, they print them and send nothing: ask the user which one to use, set `CORECI` to it and run the last command again.

```bash
VERSION=<version>   # without the rhosdt- prefix
GANGWAY=<gangway URL>
CORECI=$(oc config current-context 2>/dev/null | grep api-master-ci-devcluster ||
  oc config get-contexts -o name | grep api-master-ci-devcluster)
[ "$(printf '%s\n' "$CORECI" | grep -c .)" -eq 1 ] || { echo "core-ci contexts: ${CORECI:-none}. Log in, or set CORECI to the one to use"; CORECI=; }
SHA=$(gh api repos/openshift/redhat-opentelemetry-collector/commits/rhosdt-${VERSION} -q .sha)
[ -n "$CORECI" ] && printf 'Authorization: Bearer %s\n' "$(oc --context "$CORECI" whoami -t)" | curl -s -X POST -H @- -H 'Content-Type: application/json' \
  "${GANGWAY}/v1/executions" \
  -d "{\"job_name\":\"branch-ci-openshift-redhat-opentelemetry-collector-rhosdt-${VERSION}-images\",\"job_execution_type\":\"2\",\"refs\":{\"org\":\"openshift\",\"repo\":\"redhat-opentelemetry-collector\",\"base_ref\":\"rhosdt-${VERSION}\",\"base_sha\":\"${SHA}\"}}"
```

The reply carries the execution id and the status `TRIGGERED`; gangway does not report progress. A login page in place of the reply means gangway rejected the token: an expired core-ci token, or an app.ci one. Follow the run with the `get_prow_job_history` tool of the openshift-ci MCP server (`/otel-openshift-ci`), job `branch-ci-openshift-redhat-opentelemetry-collector-rhosdt-${VERSION}-images` with `job_type: postsubmit` (for the first run on a new branch, an error that `latest-build.txt` does not exist means the run has not started uploading yet: try again in a minute): it takes about ten minutes, and `SUCCESS` means the image was promoted to its tag.

## The tests

The config is the list of jobs; the OpenShift version, architecture and variant of each e2e job are in its `cluster_claim` and, except for `e2e-pre-merge`, in the test name, and the versions change with every release (`/otel-qe-prepare-ci`). List them:

```bash
CONFIG=release/ci-operator/config/openshift/open-telemetry-opentelemetry-operator/openshift-open-telemetry-opentelemetry-operator-rhosdt-<version>__art-build.yaml
yq '.tests[] | [.as, (.optional // false), (.cluster_claim.version // "-"), (.cluster_claim.owner // "-")] | @tsv' "$CONFIG"
```

Two tests run on every PR and are required: `e2e-pre-merge`, the critical subset of the suite (`RUN_TESTS`) on a claim of the current GA version, and `fips-check`, which has no cluster claim and checks the Go module against a FIPS allowlist. The tests that set `optional: true` are `/test` jobs: `e2e-ocp-<x>-<y>` runs the full suite; the `-arm64` and `-fips` variants run it minus an arm64 or FIPS skip list (the FIPS job claims a pool with `variant: fips` and runs `tls-scanner-run` with `PQC_CHECK` first); `e2e-ui-ocp-<x>-<y>` runs only `tests/e2e-otel-ui/collector-dashboard` (Playwright, started by Chainsaw). Every e2e job claims its cluster from a hive pool (see "Changing the matrix"); `fips-check` runs in a container and claims none.

The optional tests have `always_run: false` and `optional: true`: they start only with `/test`, and a failure does not block the merge. The rerun and abort rules are in Step 3 of `SKILL.md`.

**A job either names the tests to run or the tests to skip.** `e2e-pre-merge` sets `RUN_TESTS`, the exact list of its critical test directories; the matrix jobs set `SKIP_TESTS`, the directories (globs allowed) removed from the full suite of the step (`FULL_SUITE` in `distributed-tracing-tests-opentelemetry-premerge-commands.sh`). The tests run in one chainsaw invocation with the selector `sidecar!=legacy` (OpenShift 4.16 and later) or `sidecar!=native` (older), which keeps the sidecar variant of the cluster and every unlabeled test. Two directories run on their own after the rest, in this order: `tests/e2e-metadata-filters`, after `ANNOTATIONS_FILTER` and `LABELS_FILTER` were set on the operator, and `tests/e2e-openshift-tls-profile` last, because it changes the cluster-wide TLS profile and the MachineConfig rollout would disrupt other tests. A directory of `RUN_TESTS` that does not exist fails the job; a suite directory renamed on the branch is updated in the step's full suite list. The step itself removes some tests in every job, also when `RUN_TESTS` names them, so no job lists them: `tests/e2e-openshift/must-gather` until TRACING-7108 is fixed, and the tests of features that the product does not ship (`NOT_SHIPPED_TESTS`, today `tests/e2e/golang-flags-cgroup-runtime`: the Red Hat collector has no cgroup_runtime extension). The upstream step (`distributed-tracing-tests-opentelemetry-upstream`) has its own `NOT_SHIPPED_TESTS`, which also removes the OpAMP bridge, standalone target allocator, PHP and Ruby tests.

Two more suites run in every full-suite job, on the branches that have them, and are not in `FULL_SUITE`, so a branch without them still runs (TRACING-7122):

- `tests/e2e-instrumentation-go`, the Go test suite of the auto-instrumentation (Java, Node.js, Python, .NET, Apache HTTPD, Nginx), after the chainsaw tests: once, through `./bin/gotestsum`, with the operator's default agent images, which the product injects, and with `-skip '^TestInstrumentation$/^(php|ruby)$'`, because the product does not enable PHP and Ruby auto-instrumentation (report `junit_otel_e2e_instrumentation_go.xml`). Its OTLP sink is `OTLPSINK_IMG`, by default the image that the operator repository publishes from `main` (`ghcr.io/open-telemetry/opentelemetry-operator/e2e-test-app-otlp-sink:main`): it is not a pipeline image, because a step dependency cannot be gated per branch and `rhosdt-0.158` cannot build it. `RUN_TESTS` can name the directory. The arm64 job runs it with `GO_INSTRUMENTATION_SKIP_CASES: dotnet|apache-httpd|nginx|nginx-container-security-context`, which the step adds to the `-skip`: the Apache HTTPD agent image, which Nginx shares, is amd64 only, and the arm64 variant of the .NET test app image is broken (an arm64 app on an x86-64 base; the .NET agent itself works on arm64). The Java, Node.js and Python cases passed on arm64 against the 0.163 ART build on 2026-12-18. On `rhosdt-0.163` the suite needs operator fork PR 801 (the backport of upstream #5950, which gives its namespaces the OpenShift UID ranges); without it every case fails on the restricted SCC.
- `tests/e2e-automatic-rbac` (automatic RBAC, GA), after `tests/e2e-metadata-filters`: the step first grants the operator's service account the rules of `tests/e2e-automatic-rbac/extra-permissions-operator/` (the documented procedure lets the operator grant only what it holds) and restarts the operator pods. Only the full suite runs it.

Every full-suite test runs: the `install` step (`operator-sdk run bundle` in `opentelemetry-operator-system`), `install-operators` with the `OPERATORS` list of the test (Tempo and AMQ Streams everywhere; the Cluster Observability Operator, Loki and Logging in the job that runs the LokiStack test, see "What the matrix samples"), then `distributed-tracing-tests-opentelemetry-premerge` with the `SKIP_TESTS` of that version, and the `openshift-observability-qe-agent` post step (`AGENT_SKILL: otel`, `JIRA_PROJECT: TRACING`; `otel-ui` and `OOC` for the UI test). The tests run as they are in the pull request: the modifications of `/otel-qe-prepare-operator-tests` count once they are in the PR or on the branch.

Before any test runs, the step removes from its copy of the tests the `image:` fields that pin the community contrib collector and the `ingress-ready` nodeAffinity of the target allocator tests, and fails if either is left (TRACING-7122); the Konflux pipelines do the same, so the branch keeps them as upstream has them. The step checks that the installed operator is the image built from the PR and patches `RELATED_IMAGE_COLLECTOR` and `RELATED_IMAGE_TARGET_ALLOCATOR` into the CSV; the metadata filter variables are patched the same way. Step files: `ci-operator/step-registry/distributed-tracing/tests/opentelemetry/premerge/` and `.../opentelemetry-ui/premerge/`.

## What the matrix samples

The optional jobs are few on purpose (TRACING-7036): each one covers something that no other job and no Konflux scenario does.

| Job | The only run of |
|---|---|
| plain job on the lowest version (the floor of the bundle) | the minimum supported OpenShift version; it is also the only matrix job on legacy sidecars (the Konflux scenario of the lower version runs them too) |
| plain job on the newest version | the newest OpenShift version; it skips the fewest tests, so it also runs the tests that need that version |
| `-arm64` | arm64; it skips the tests whose images have no working arm64 build (the Apache HTTPD and Nginx agent: nginx, apache and multi-multicontainer; the .NET test app: dotnet), the tests of operators it does not install (LokiStack, OSSM) and those its OpenShift version lacks (httpRoute needs the Gateway API CRDs, which OpenShift ships from 4.19). Re-checked on an arm64 cluster on 2026-12-18 |
| `-fips` | a FIPS cluster and the TLS scan; it also installs the Cluster Observability Operator, Loki and Logging and runs the LokiStack test: it is the only matrix job that does. The plain jobs skip it (the Loki Operator of the lowest version has no OTLP ingestion, and the catalog of the newest version may not have Loki and Logging yet); the Konflux scenario of the newer version runs it too, with the default channels of its catalog |
| `e2e-ui-ocp-<x>-<y>` | the console dashboard test |

The arm64 and FIPS jobs sit on versions between the lowest and the newest, so they also sample the versions in between. The Konflux integration tests add the full suite on two more versions, on the ART build, but their pipeline skips tests that only the matrix runs (the `skip_tests` default of the e2e pipeline, for example the AWS exporter tests, and `tests/e2e-openshift-tls-profile`, which is not in its list of directories). At least one plain full-suite job therefore stays.

Do not add a plain job on a version in between unless it runs a test that no other job runs. Compare its `SKIP_TESTS` and `OPERATORS` with every other job: a job adds only a version when its lists equal those of another plain job, or when every test it runs and every operator it installs is also run and installed by another job or a Konflux scenario. Three plain jobs on versions in between were removed that way: one had the lists of the lowest plain job, one skipped more than the newest with the same operators, and one ran only the LokiStack test beyond the newest, which the FIPS job and Konflux run. That last removal has a cost: the LokiStack test now runs in the matrix only on a FIPS cluster, with the Loki and Logging channel that the FIPS job pins. When the catalog of the newest version gets Loki and Logging, move their installation and the LokiStack test to its plain job.

## Changing the matrix

- Another OpenShift version for a test: change `cluster_claim.version` and rename the test (`e2e-pre-merge` keeps its name). Test names cannot contain dots, so the version is written `4-20`. The `obs` pools are in `clusters/hosted-mgmt/hive-pools-openshift-observability/` (amd64, arm64 and FIPS; FIPS pools carry `variant: fips`); the shared `openshift-ci` pools in `clusters/hosted-mgmt/hive-pools-openshift-ci/` can cover a version the `obs` pools do not have, and other repositories claim them too.
- A version without any hive pool: an IPI test on `aws-observability`, `azure-observability` or `gcp-observability`. Its payload and the `openshift-install` binary must be the same version: the installer comes from `releases.latest`, so an IPI test of another version needs `latest` set to that version, not only `OPENSHIFT_INSTALL_RELEASE_IMAGE_OVERRIDE`. Prefer a claim.
- Tests to run or skip on one version: `RUN_TESTS` or `SKIP_TESTS` of that test (the model is described above).
- Regenerate with `CONTAINER_ENGINE=podman make ci-operator-config jobs registry-metadata` and validate on the release PR with `/pj-rehearse pull-ci-openshift-open-telemetry-opentelemetry-operator-rhosdt-<version>-art-build-<test>`.

## Other jobs of the operator

- **`main`** has two configs. `...-main__upstream.yaml` builds the upstream operator from the PR (default collector, no collector built) and is laid out like `art-build`: `upstream-e2e-pre-merge` is required and runs the critical tests, and the other `upstream-*` tests (the full suite per OpenShift version, and the console UI test) are optional `/test` jobs on claimed clusters (check `ci/prow/upstream-<test>`). Its step is `distributed-tracing-tests-opentelemetry-upstream`, which takes `RUN_TESTS` or `SKIP_TESTS` like the premerge step and runs `tests/e2e-otel` from the PR source, like every other suite. `...-main__periodics.yaml` only runs the weekday rebasebot job. They are not part of release testing.
- The disconnected job of `distributed-tracing-qe` is not part of the OTEL release testing; `/otel-qe-verify-disconnected-mirroring` covers the mirroring check.
