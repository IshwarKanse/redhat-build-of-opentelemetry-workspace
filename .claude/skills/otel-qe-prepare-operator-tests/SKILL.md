---
name: otel-qe-prepare-operator-tests
description: Prepare the OpenTelemetry operator repository's product branch (rhosdt-<version>) for QE product/pre-GA testing (the e2e matrix jobs in OpenShift CI, the Konflux integration tests, IBM P/Z, and other product-branch test flows) — clones/syncs the branch and applies the modifications it needs for testing. Use when the user asks to prepare, sync, or set up the OpenTelemetry operator repo for product testing.
---

# Prepare OpenTelemetry Operator for Testing

## Repository Setup

### Clone and Checkout Product Branch

Ask the user for the release version (e.g. `0.158`) if not provided as an argument. Use `rhosdt-<version>` as the branch name throughout.

The product branch lives in `openshift/open-telemetry-opentelemetry-operator`.

The modifications below reach CI in two ways. The e2e matrix jobs of the product branch (`/otel-qe-ocp-ci-tests`) run the tests of the pull request they are triggered on, so open the modifications as a pull request to `rhosdt-<version>`: that pull request is the first choice for running the matrix for the release, and the modifications are what it tests. A test directory that the job lists in `release` must exist in the pull request (see "Test Lists of the OpenShift CI Jobs" below). The Konflux integration tests clone `rhosdt-<version>` of `openshift/open-telemetry-opentelemetry-operator`, so they see the modifications once the pull request is merged. Applying them in a local clone does not change what CI runs.

```bash
git clone git@github.com:openshift/open-telemetry-opentelemetry-operator.git
cd open-telemetry-opentelemetry-operator
git checkout rhosdt-<version>
```

If the repo is already present (check for a directory named `open-telemetry-opentelemetry-operator` with `origin` pointing at `openshift/open-telemetry-opentelemetry-operator`), `cd` into that directory and sync with the product branch. This clone is disposable test-fixture scratch space, not a place for uncommitted work — confirm that with the user before running `git clean -fd`, since it deletes untracked files:

```bash
cd open-telemetry-opentelemetry-operator
git restore .
git clean -fd
git checkout rhosdt-<version>
git pull --rebase origin rhosdt-<version>
```

## Product Branch Modifications

The pre-merge jobs of the product branch (`e2e-pre-merge` and the e2e matrix jobs in `release`, see `otel-qe-ocp-ci-tests/references/ci-job-layout.md`) run the chainsaw tests exactly as they are in the pull request and apply none of the modifications below themselves. On the pull request that carries the modifications, they test the modified tests; on any other pull request, the tests of that pull request.

The `rhosdt-<version>` branch must contain the following modifications for product testing. The last subsection, "Collector Image and nodeAffinity: Done at Test Time", is the exception: the branch keeps that content, and the test runs change it.

### Scope of the changes

Limit every edit to `tests/`. The branch also holds the ART build inputs — `Dockerfile.art`, `Dockerfile.ta.art`, `bundle/art.yaml`, `bundle/image-references` and `bundle/opentelemetry-product.package.yaml` — which drive the product build. Test preparation must not change them.

### Additional e2e-otel Component Tests

The end-to-end tests for OpenTelemetry Collector components live in `tests/e2e-otel/` on `main` of `openshift/open-telemetry-opentelemetry-operator`. Bring the copy on the product branch up to date with the latest tests from `main`, which replaces what the branch has:

```bash
git fetch origin main &&
  rm -rf tests/e2e-otel &&
  git checkout FETCH_HEAD -- tests/e2e-otel &&
  git add -A -- tests/e2e-otel
```

These tests provide configuration blueprints and testing patterns for various OpenTelemetry receivers, processors, exporters, and extensions.

### Additional UI Test (OpenShift Console)

Copy `tests/e2e-otel-ui` from [distributed-tracing-qe](https://github.com/openshift/distributed-tracing-qe/tree/main/tests/e2e-otel-ui) to `tests/e2e-otel-ui/` unchanged, including `Dockerfile.playwright`. It verifies the OpenTelemetry Collector dashboard in the OpenShift console (Observe > Dashboards) with Playwright and is run by the `e2e-ui-ocp-<x>-<y>` pre-merge job. From a distributed-tracing-qe clone: `git archive origin/main tests/e2e-otel-ui | tar -x -C <operator-repo>`.

This repo's `.gitignore` ignores `package-lock.json`, but the test runs `npm ci` and needs `tests/e2e-otel-ui/collector-dashboard/ui/package-lock.json`. Add the same entries as distributed-tracing-qe to `.gitignore`, once per branch:

```
!tests/e2e-otel-ui/collector-dashboard/ui/package-lock.json
tests/e2e-otel-ui/**/artifacts/
tests/e2e-otel-ui/**/playwright-report/
tests/e2e-otel-ui/**/test-results/
```

### Test Lists of the OpenShift CI Jobs

The pre-merge jobs run the test directories listed in `release` (see "The tests" in `otel-qe-ocp-ci-tests/references/ci-job-layout.md`). When a test directory that those lists name is renamed or removed on the branch, update the lists in `release` as well (`/otel-qe-prepare-ci`); a listed directory that does not exist fails the job.

### Collector Image and nodeAffinity: Done at Test Time

The branch keeps two kinds of upstream test content that the product runs differently. Do not edit them on the branch:

- Some `OpenTelemetryCollector` CRs under `tests/` (in `tests/e2e-otel/` and in upstream tests such as `tests/e2e/smoke-collector/` and `tests/e2e-openshift/`) pin `image: ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-contrib:...`. The product runs them with the operator's default image, the Red Hat collector.
- The target allocator tests (`tests/e2e-targetallocator-cr/`, `tests/e2e-targetallocator/targetallocator-features/`) require nodes labeled `ingress-ready`, as on kind.

The OpenShift CI premerge step (`distributed-tracing-tests-opentelemetry-premerge` in `release`) and the Konflux integration pipelines (`konflux/integration-tests` in distributed-tracing-qe) remove both from their copy of the tests before any test runs, and fail if either is left (TRACING-7122). The Konflux clusters use hosted control planes, whose nodes cannot be labeled.

A flow that runs the tests from a local clone (IBM P/Z, a manual run) does the same in the clone, without committing the result. It needs [`yq`](https://github.com/mikefarah/yq) v4, and the `sed -i` is the GNU form (on macOS use `gsed -i`, or `sed -i ''` with BSD sed):

```bash
CONTRIB_IMAGE_REGEX='^\s*image:.*opentelemetry-collector-releases/opentelemetry-collector-contrib'
contrib_files=$(grep -rlE --include='*.yaml' --include='*.yml' "${CONTRIB_IMAGE_REGEX}" tests/ || true)
if [[ -n "${contrib_files}" ]]; then
  echo "Removing the contrib collector image from: $(tr '\n' ' ' <<< "${contrib_files}")"
  # shellcheck disable=SC2086 # one file per line, the paths have no spaces
  sed -i -E '/^\s*image:.*opentelemetry-collector-releases\/opentelemetry-collector-contrib/d' ${contrib_files}
fi
affinity_files=$(grep -rl --include='*.yaml' --include='*.yml' 'ingress-ready' tests/ || true)
for affinity_file in ${affinity_files}; do
  echo "Removing the ingress-ready nodeAffinity from ${affinity_file}"
  yq -i 'del(.. | select(tag == "!!map" and has("nodeAffinity")) | select([.nodeAffinity | .. | select(tag == "!!map" and has("key") and .key == "ingress-ready")] | length > 0) | .nodeAffinity)' "${affinity_file}"
  yq -i 'del(.. | select(tag == "!!map" and has("affinity")) | select((.affinity | tag) == "!!map" and (.affinity | length) == 0) | .affinity)' "${affinity_file}"
done
prepared=true
if grep -rnE --include='*.yaml' --include='*.yml' "${CONTRIB_IMAGE_REGEX}" tests/; then
  echo "ERROR: the tests above still pin the contrib collector image."
  prepared=false
fi
if grep -rn --include='*.yaml' --include='*.yml' 'ingress-ready' tests/; then
  echo "ERROR: the tests above still require ingress-ready nodes."
  prepared=false
fi
[[ "${prepared}" == "true" ]] && echo PASS || echo FAIL
```

## Verify Modifications

Confirm each modification above actually landed before running any tests — a silent no-op (an empty `tests/e2e-otel/` from a failed sync, an ignored lock file) surfaces later as confusing test failures instead of an obvious setup error. Run all four checks and report each as pass/fail; if any fails, fix the corresponding step above and re-verify before proceeding:

```bash
echo "=== e2e-otel tests present ==="
COUNT=$(find tests/e2e-otel -name 'chainsaw-test.yaml' 2>/dev/null | wc -l)
echo "$COUNT chainsaw-test.yaml files found"; [ "$COUNT" -gt 0 ] && echo PASS || echo FAIL

echo "=== UI test copied and its lock file is not ignored ==="
if [ -f tests/e2e-otel-ui/collector-dashboard/chainsaw-test.yaml ] && ! git check-ignore -q tests/e2e-otel-ui/collector-dashboard/ui/package-lock.json; then
  echo PASS
else
  echo FAIL
fi

echo "=== ART build inputs untouched ==="
if git diff --name-only | grep -E '^(Dockerfile\.art|Dockerfile\.ta\.art|bundle/)'; then
  echo FAIL
else
  echo PASS
fi

echo "=== changed test files still parse as valid YAML ==="
FAILED=0
for f in $(git diff --name-only --diff-filter=d HEAD -- tests/ | grep '\.yaml$'); do
  python3 -c "import sys, yaml; list(yaml.safe_load_all(open(sys.argv[1])))" "$f" || { echo "INVALID YAML: $f"; FAILED=1; }
done
[ "$FAILED" -eq 0 ] && echo PASS || echo FAIL
```
