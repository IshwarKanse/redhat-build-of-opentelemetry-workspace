---
name: otel-qe-ocp-ci-tests
description: Run the OpenTelemetry operator e2e test matrix in OpenShift CI, as the optional pre-merge jobs of the product branch (rhosdt-<version>) triggered with /test on a pull request, and post their final results as a table in a comment on that pull request. Use when release testing of a new product version runs the matrix (a sample of the supported OCP versions, FIPS, arm64 and the console UI), when a job of the matrix must be run or rerun for a pull request, or when the testing on a pull request is finished and the results need posting on it.
argument-hint: '{version} [pr-number] to run the matrix (e.g. "0.158", or "0.158 350" for a given PR), OR "collect {pr-number}" to post the final results on a PR (e.g. "collect 350")'
---

# OpenTelemetry e2e matrix in OpenShift CI

The full e2e test matrix of the Red Hat build of OpenTelemetry operator runs in OpenShift CI as **optional presubmits of the product branch** `rhosdt-<version>` of `openshift/open-telemetry-opentelemetry-operator`, started with `/test <job>` comments on a pull request. What the jobs build and test, the job list, the config and the artifact locations: [references/ci-job-layout.md](references/ci-job-layout.md). Read it first.

The shipped artifact, the ART FBC, is not what these jobs test. The Konflux integration tests (ITS) cover it on every build; see `/otel-art-reference` (`RELEASE.md`, "Release checks").

## Modes

| Arguments | Mode | Run |
|---|---|---|
| A version (`0.158`), optionally a PR number | Run the matrix | Steps 1-4 |
| `collect` and a PR number (`collect 350`) | Final status collection | Steps 5-6 only |
| Nothing, or ambiguous | — | Ask which one before doing anything |

The two modes run in separate sessions, usually days apart: collection starts only when the user says testing on the PR is finished (see [references/final-status-collection.md](references/final-status-collection.md)). The PR of the collection is the one the jobs ran on, open or merged.

## Prerequisites

1. The `gh` CLI must be authenticated.
2. `yq` on the PATH (Step 2), and a clone of `release` in the workspace (or `gh api` access to it) to read the job list.
3. For artifacts and job history: the openshift-ci MCP server, set up and logged in to the private deck with the core-ci token as `/otel-openshift-ci` describes (if its tools are missing, ask the user to install it and wait). The results themselves come from GitHub and need no login.

## Steps

### Step 1: Pick the pull request

The jobs run on a pull request to `rhosdt-{VERSION}`. Never open a pull request just to run them: the productization process always has one open on the branch (the test preparation of `/otel-qe-prepare-operator-tests`, the version bump of the ART configuration in `bundle/`, a backport, a MintMaker dependency update), and the jobs build and test whatever that pull request contains.

1. **The PR the user named** (second argument).
2. Otherwise list the open pull requests of the branch and let the user choose:
   ```bash
   gh pr list --repo openshift/open-telemetry-opentelemetry-operator --base rhosdt-{VERSION} --state open \
     --json number,title,author,headRefName -q '.[] | "\(.number)\t\(.author.login)\t\(.headRefName)\t\(.title)"'
   ```
   The test-preparation PR is the best choice when it is open: the tests the jobs run are the ones it changes. Any other PR of the process works; a PR that merges while the jobs run keeps its statuses, only a new commit on it aborts them.
3. If none is open, say so and wait for the next one; do not create one.

`{PR_NUMBER}` is the number of the chosen PR. The always-run jobs (`art-build-images`, `art-build-ci-bundle-opentelemetry-bundle`, `art-build-fips-check`, `art-build-e2e-pre-merge`) start on their own; wait for `art-build-images` to pass before Step 3, the optional jobs build the same images and fail the same way.

### Step 2: List the jobs of the matrix

The jobs are the optional tests of the pre-merge config (the file name carries no OCP version; the version is in every test):

```bash
CONFIG=release/ci-operator/config/openshift/open-telemetry-opentelemetry-operator/openshift-open-telemetry-opentelemetry-operator-rhosdt-{VERSION}__art-build.yaml
yq '.tests[] | select(.optional == true) | .as' "$CONFIG"
```

The always-run `e2e-pre-merge` and `fips-check` jobs are not in that list; they start on their own and are part of the matrix results all the same (Step 5).

Every name is triggered as `/test art-build-<name>` (variant prefix `art-build`). `/test ?` as a PR comment lists them as well. Every job in that list is part of release testing; none is skipped without the user saying so.

### Step 3: Trigger the jobs

One job first, so a problem with the build or the branch shows up once and not in every job. Use the plain full-suite job of the newest OpenShift version: it runs the most tests, and the pool of the lowest version keeps no cluster ready. If its pool is empty too (`NoClusters`), wait and rerun it. `CONFIG` is the variable of Step 2; a new shell needs it set again:

```bash
FIRST=$(yq '.tests[] | select(.optional == true) | .as' "$CONFIG" | grep -E '^e2e-ocp-[0-9]+-[0-9]+$' | sort -t- -k3,3n -k4,4n | tail -1)
gh pr comment {PR_NUMBER} --repo openshift/open-telemetry-opentelemetry-operator --body "/test art-build-${FIRST:?no plain e2e-ocp-<x>-<y> job in $CONFIG}"
echo "First job: ${FIRST}"
```

While it runs, read `artifacts/${FIRST}/install-operators/finished.json` of the run with `get_prow_artifact_content` (`run_url`: the Details link of its check). Its steps are `install` (the bundle), `install-operators` and `distributed-tracing-tests-opentelemetry-premerge`, and a step's directory is uploaded when that step ends (`/otel-openshift-ci`, `references/logs-and-artifacts.md`); until then the file is not found. `"passed": true` means the images built, the operators installed and the chainsaw tests have started: the build and the branch are fine, so trigger the rest. It does not prove that the Cluster Observability Operator, Loki and Logging install: only the jobs that list them in `OPERATORS` (the FIPS job) install them. If `install` or `install-operators` failed (`"passed": false`; read that step's log with `get_prow_artifact_content` and `step`), or the job ended before them (an image build, `NoClusters`: `failed_steps` of `get_prow_job_run`), fix that before triggering the rest. Trigger the rest, every other job of the Step 2 list, on one line. The block sets `FIRST` again, because the shell of the first block is gone by now, and posts nothing when `FIRST` or `REST` is empty; an empty `FIRST` would trigger the first job a second time and abort its run:

```bash
FIRST=$(yq '.tests[] | select(.optional == true) | .as' "$CONFIG" | grep -E '^e2e-ocp-[0-9]+-[0-9]+$' | sort -t- -k3,3n -k4,4n | tail -1)
REST=$(yq '.tests[] | select(.optional == true) | .as' "$CONFIG" | grep -vxF "${FIRST:?no plain e2e-ocp-<x>-<y> job in $CONFIG}" | sed 's/^/art-build-/' | paste -sd' ' -)
gh pr comment {PR_NUMBER} --repo openshift/open-telemetry-opentelemetry-operator --body "/test ${REST:?no other optional job in $CONFIG}"
```

Behaviors to plan around:
- A new commit on the PR aborts the running jobs and reruns only the always-run ones. The optional jobs must be triggered again with `/test`.
- `/test all` does not run the optional jobs. `/retest` reruns only the failed always-run jobs.
- `/test <name>` reruns one job; the others are not affected.
- The arm64 job needs the multi-arch collector image ("Promoting the collector image" in [references/ci-job-layout.md](references/ci-job-layout.md)); a failure at the collector pods right after the collector branch changed is that, not the operator.
- `NoClusters: No clusters in pool are ready to be claimed` means the hive pool is empty (the pool of the lowest version holds one cluster at a time and starts cold); wait and rerun.

### Step 4: Report

Tell the user the PR, the jobs triggered, and that the results arrive as checks on the PR (`gh pr checks {PR_NUMBER} --repo openshift/open-telemetry-opentelemetry-operator`). For a failing job, check its `openshift-observability-qe-agent` step first (`get_prow_job_run` on the Details link, then `get_prow_artifact_content` with `step: openshift-observability-qe-agent`; `/otel-openshift-ci`, `references/logs-and-artifacts.md`).
