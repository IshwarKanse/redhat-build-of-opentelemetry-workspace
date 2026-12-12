---
name: otel-openshift-ci
description: Use when working with OpenShift CI (Prow, ci-operator, app.ci, core-ci) - reading the logs, artifacts, JUnit results or run history of a CI job or a pull request check, finding why a Prow job failed, or pulling an image from OpenShift CI, such as a promoted image (ocp/builder:rhel-9-golang-*, registry.ci.openshift.org, quay-proxy.ci.openshift.org), a pipeline image a job built in its ci-op namespace, or an OpenShift release payload and its component images.
---

# OpenShift CI job logs and images

Reading the logs of OpenShift CI jobs and pulling CI images works the same for every repository in OpenShift CI; the references use the OpenTelemetry repositories as examples. Running the OpenTelemetry e2e matrix of a release and posting its results is `/otel-qe-ocp-ci-tests`.

## Log in to OpenShift CI

OpenShift CI has two clusters to log in to, each with the user's own OAuth token (a ServiceAccount token does not work). The logs of public jobs, the pipeline images and released OpenShift payloads need neither.

| Cluster | Needed for | Token page | Its `oc` context name contains |
|---|---|---|---|
| `app.ci` | the CI registries `quay-proxy.ci.openshift.org` and `registry.ci.openshift.org`: promoted images and the release payloads CI keeps ([references/images.md](references/images.md)) | https://oauth-openshift.apps.ci.l2s4.p1.openshiftapps.com/oauth/token/request | `api-ci-l2s4` |
| `core-ci` | Prow, since 2026-12-11: the private QE deck (the MCP server below) and gangway | https://oauth-openshift.apps.master.ci.devcluster.openshift.com/oauth/token/request | `api-master-ci-devcluster` |

1. The user opens the token page of the cluster, signs in with Red Hat SSO and runs the `oc login` command it shows. The tokens are theirs: never ask for one or print it.
2. Each `oc login` makes its cluster the current context, so name the cluster on every `oc` command of this skill: `--context <context>`. The context is the current one when it belongs to the cluster, as it does right after the login; otherwise the only context that `oc config get-contexts -o name | grep <the text in the table>` lists. When that lists several (logins as other users, or other projects), ask the user which one to use and never pick one: another user's token can be expired or lack access. The commands below do this and print the contexts when there is not exactly one. `oc --context <context> whoami` prints their user. If other work relies on the previous current context, the user switches back with `oc config use-context <previous context>`.
3. A 401 or 403 later means the token expired, or is a token of the other cluster: repeat step 1 for the cluster in the table.

For pulling images, pass the app.ci token on stdin, so it stays out of `ps` and the shell history:

```bash
APPCI=$(oc config current-context 2>/dev/null | grep api-ci-l2s4 ||
  oc config get-contexts -o name | grep api-ci-l2s4)
[ "$(printf '%s\n' "$APPCI" | grep -c .)" -eq 1 ] || { echo "app.ci contexts: ${APPCI:-none}. Log in, or set APPCI to the one to use"; APPCI=; }
[ -n "$APPCI" ] &&
  oc --context "$APPCI" whoami -t | podman login -u "$(oc --context "$APPCI" whoami)" --password-stdin quay-proxy.ci.openshift.org
```

## The openshift-ci MCP server

This skill depends on the openshift-ci MCP server ([openshift-eng/openshift-ci-mcp](https://github.com/openshift-eng/openshift-ci-mcp)), v0.6.0 or newer. Read job history, runs, step logs and artifacts with its tools: `get_prow_job_history`, `get_prow_job_run`, `get_prow_artifacts` and `get_prow_artifact_content`. They work the same for public runs and for the private QE deck; [references/logs-and-artifacts.md](references/logs-and-artifacts.md) maps each need to a tool call.

Read CI job data (runs, logs, artifacts, history) only through these tools. **If they are not available, stop and ask the user to install the server** with the steps below, and continue once it is installed; do not install or register it for them, and do not read the data another way.

The user installs it once, either with Go 1.25.9 or newer (an older Go downloads that toolchain unless `GOTOOLCHAIN=local`):
```bash
claude mcp add --scope user openshift-ci -- go run github.com/openshift-eng/openshift-ci-mcp/cmd/openshift-ci-mcp@v0.6.0
```
or with the release binary of [v0.6.0](https://github.com/openshift-eng/openshift-ci-mcp/releases/tag/v0.6.0) for their platform (`darwin` or `linux`, `amd64` or `arm64`; the example is for Apple Silicon):
```bash
gh release download v0.6.0 --repo openshift-eng/openshift-ci-mcp --pattern 'openshift-ci-mcp-darwin-arm64' --dir ~/.local/bin
chmod +x ~/.local/bin/openshift-ci-mcp-darwin-arm64
claude mcp add --scope user openshift-ci -- ~/.local/bin/openshift-ci-mcp-darwin-arm64
```
In Codex, they register the same command as an MCP server named `openshift-ci` in the Codex configuration. The server then appears in new sessions. With the Go route the first start compiles it (about 20 seconds, longer when Go downloads its toolchain) and can time out; the next session starts it from the build cache.

**v0.6.0 needs `PROW_DECKS`:** Prow moved from app.ci to core-ci on 2026-12-11, and v0.6.0 still has the old hosts of the decks built in, so all its Prow tools fail, for public runs too. Until a release with the new hosts exists, the user also sets `PROW_DECKS`, the JSON in [references/logs-and-artifacts.md](references/logs-and-artifacts.md) ("openshift-ci-mcp v0.6.0"). It holds no secret, so it can go into the registration: put `-e PROW_DECKS='<the JSON>'` between `openshift-ci` and `--` in the `claude mcp add` command above (in Codex, an `env` entry of the server), which also works when Claude Code is not started from a shell. A server already registered under that name makes `claude mcp add` stop with "already exists": remove it first with `claude mcp remove --scope user openshift-ci`. Exporting it in the shell they start Claude Code or Codex from works too.

**Private deck:** the server reads `OPENSHIFT_CI_TOKEN` when it starts. The user logs in to core-ci (above) and exports its token in the shell they start Claude Code or Codex from:
```bash
CORECI=$(oc config current-context 2>/dev/null | grep api-master-ci-devcluster ||
  oc config get-contexts -o name | grep api-master-ci-devcluster)
[ "$(printf '%s\n' "$CORECI" | grep -c .)" -eq 1 ] || { echo "core-ci contexts: ${CORECI:-none}. Log in, or set CORECI to the one to use"; CORECI=; }
[ -n "$CORECI" ] && export OPENSHIFT_CI_TOKEN="$(oc --context "$CORECI" whoami -t)"
```
A 401 from a tool that names `OPENSHIFT_CI_TOKEN` means the token is missing, expired, or an app.ci token, which the deck rejects: they refresh the variable and restart the session (or the server). Public runs need no token.

What the server cannot read: runs on the `origin-ci-private` deck (deck-internal), which this skill does not cover; the run-level files of a job while it runs (`get_prow_job_run` reports `state: running`, and each step's own directory appears as that step ends, references/logs-and-artifacts.md); and a whole file over 1 MiB, such as `ci-operator-step-graph.json` (use `failed_steps` of `get_prow_job_run`; `tail_lines` and `grep` work on larger files).

## Pick the reference

| Need | Read |
|---|---|
| Logs, artifacts, JUnit results or run history of a job or PR check; why a job failed | [references/logs-and-artifacts.md](references/logs-and-artifacts.md) |
| An image CI keeps under a name: a builder image such as `ocp/builder:rhel-9-golang-1.26-openshift-5.0`, an OpenShift release image, an image a postsubmit promoted | [references/images.md](references/images.md), "Promoted images" |
| An image a job built for a PR (`pipeline:<image>`) | [references/images.md](references/images.md), "Pipeline images" |
| An OpenShift release payload or one of its component images (`ocp/release:4.22.0-0.nightly-*`, a CI payload) | [references/images.md](references/images.md), "OpenShift release payloads" |

## Common mistakes

| Mistake | Fix |
|---|---|
| Looking for a job on public Prow or in Sippy when its repository reports to a private deck | The host of the check's Details link on the PR tells which deck (references/logs-and-artifacts.md, "Where a job reports") |
| A link from before 2026-12-11 names a host under `apps.ci.l2s4.p1.openshiftapps.com`, which answers 503 | Prow moved to core-ci. A link of the public or `qe-private-deck` bucket can go to the MCP tools as it is (with v0.6.0 only with `PROW_DECKS` set): they read the run from the current host. Otherwise swap the host for the one in the table of references/logs-and-artifacts.md |
| The private deck or gangway rejects the token, while image pulls work | They take a core-ci token, the registries an app.ci one: log in to core-ci ("Log in to OpenShift CI") |
| `registry.ci.openshift.org` answers `name unknown` for a promoted image | The image is only in QCI: pull it through `quay-proxy.ci.openshift.org` |
| A component image of a nightly payload answers `not authorized` with the app.ci token | Nightly components are ART builds in `quay.io/openshift-release-dev/ocp-v4.0-art-dev`: use a quay.io pull secret with access to it, or a CI-built payload |
| Pulling a pipeline image of a job that ended hours ago | Its `ci-op-*` namespace is gone, 1 hour after its last pod: rerun a job of the PR, or copy the image while the namespace exists |
| `podman pull $IMG:latest` in zsh pulls a mangled name | zsh reads `:l`, `:u` and other letters after `$IMG` as modifiers: write `"${IMG}:latest"` |
| The pulled image is arm64 on an Apple Silicon Mac | Add `--platform linux/amd64` to `podman pull` |
