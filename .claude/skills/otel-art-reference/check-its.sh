#!/bin/bash
# Show the Konflux integration test (ITS) results of the FBC images that you are going to release.
#
# Input: the digest-pinned FBC pullspecs, comma-separated (the `pullspecs` value that
# get-fbc-images.sh prints). For every FBC image it finds the newest build Snapshot of that exact
# digest in the tenant and prints, as YAML, the result of the scenarios of its OCP version. The
# result is kept on the Snapshot, so it also works after the PipelineRuns are cleaned up. A build
# Snapshot is the push Snapshot of the FBC build (label test.appstudio.openshift.io/type=component);
# release-from-fbc puts the same digest in stage and prod Snapshots (type override) that have no OCP
# version, and those are skipped. Scenarios exist only for a subset of the OCP versions, and a
# scenario also starts on the Snapshots of the other OCP versions and ends there in seconds; those
# runs are not listed. The exit code is 1 when an image has no build Snapshot, its OCP version
# cannot be read, or a result is missing, still running or not passed, so that it can gate the
# release; the failing images and tests are then listed on stderr after the YAML.
#
# The e2e pipeline reruns failed tests (TRACING-7123). For every e2e scenario run the output has
# flaky_tests (failed, then passed on a rerun) and failing_tests (never passed), read from the results
# of its opentelemetry-e2e-tests TaskRun: live, or from KubeArchive after the run is pruned. They are
# `unknown` when the TaskRun or its results cannot be read, as for runs older than the rerun. Flaky
# tests are also listed on stderr; they do not change the exit code.
#
# Usage: check-its.sh '<pullspec>,<pullspec>,...'
# Environment: NAMESPACE - default art-rhosdt-tenant, KONFLUX_UI - base URL of the Konflux UI
#              (default is the one of kflux-ocp-p01). `oc` must be logged in to the Konflux cluster.
set -euo pipefail

PULLSPECS="${1:?Usage: $0 '<pullspec>,<pullspec>,...' (the digest-pinned FBC pullspecs)}"
NAMESPACE="${NAMESPACE:-art-rhosdt-tenant}"
KONFLUX_UI="${KONFLUX_UI:-https://konflux-ui.apps.kflux-ocp-p01.7ayg.p1.openshiftapps.com}"
[[ "$NAMESPACE" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || { echo "ERROR: NAMESPACE is not a valid namespace name" >&2; exit 1; }
# KubeArchive of kflux-ocp-p01. Not configurable, because the oc token is sent to it.
KUBEARCHIVE_URL=https://kubearchive-api-server-product-kubearchive.apps.kflux-ocp-p01.7ayg.p1.openshiftapps.com
[[ "$KONFLUX_UI" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$ ]] || { echo "ERROR: KONFLUX_UI must be an https:// base URL without a path" >&2; exit 1; }

digests='[]'
IFS=',' read -ra specs <<<"$PULLSPECS"
for spec in "${specs[@]}"; do
  [[ "$spec" =~ ^[a-z0-9./_-]+@(sha256:[0-9a-f]{64})$ ]] || { echo "ERROR: not a pullspec pinned by digest: ${spec:0:80}" >&2; exit 1; }
  digests=$(jq -c --arg d "${BASH_REMATCH[1]}" '. + [$d]' <<<"$digests")
done

# The scenarios with an OCP version: the e2e and upgrade scenarios of every FBC application. An e2e
# scenario runs the e2e pipeline, which reruns failed tests and reports them.
scenarios=$(oc get integrationtestscenario -n "$NAMESPACE" -o json |
  jq -c '[.items[] | {name: .metadata.name, app: .spec.application,
    ocp: ((.spec.params // [])[] | select(.name == "ocp_version") | .value),
    e2e: any(.spec.resolverRef.params[]?; .name == "pathInRepo" and ((.value // "") | endswith("opentelemetry-operator-e2e-test-fbc-pipeline.yaml")))}]')

# The results flaky-tests and failing-tests of the opentelemetry-e2e-tests TaskRun of a PipelineRun,
# as {"flaky": "...", "failing": "..."}, or {} when they cannot be read. The live TaskRun is tried
# first, then KubeArchive. The token is passed to curl on stdin, so it is not in the process list.
task_results() {
  local sel="tekton.dev/pipelineRun=$1,tekton.dev/pipelineTask=opentelemetry-e2e-tests" json out
  json=$(oc get taskrun -n "$NAMESPACE" -l "$sel" -o json 2>/dev/null) || json=''
  if [[ -z "$json" ]] || [[ "$(jq '.items | length' <<<"$json" 2>/dev/null)" != "1" ]]; then
    json=$(oc whoami -t 2>/dev/null | sed 's/^/Authorization: Bearer /' |
      curl -sf --max-time 30 -H @- -G "${KUBEARCHIVE_URL}/apis/tekton.dev/v1/namespaces/$NAMESPACE/taskruns" \
        --data-urlencode "labelSelector=$sel" 2>/dev/null) || json=''
  fi
  [[ -n "$json" ]] || json='{}'
  out=$(jq -c 'if (.items | length) == 1 then .items[0] | (.status.results // .status.taskResults // [])
      | (map({key: .name, value: .value}) | from_entries) as $r
      | if ($r | has("flaky-tests") and has("failing-tests")) then {flaky: $r["flaky-tests"], failing: $r["failing-tests"]} else {} end
    else {} end' <<<"$json" 2>/dev/null) || out='{}'
  jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 <<<"$out" || out='{}'
  echo "$out"
}

snapshots=$(oc get snapshot -n "$NAMESPACE" --chunk-size=0 -o json)

# The build Snapshot and the scenario runs of every digest, as JSON; rendered as YAML further below.
all=$(jq -c --argjson digests "$digests" --argjson scenarios "$scenarios" --arg ui "${KONFLUX_UI%/}" --arg ns "$NAMESPACE" '
    # The values come from Snapshot annotations that a tenant maintainer can edit, and the output
    # goes to people and AI agents: print only names made of safe characters, never raw text.
    def safe: tostring | gsub("[^A-Za-z0-9._:-]"; "?");
    def secs: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    def dur($s; $e): if $e == null or $s == null then "none"
      else (try (($e | secs) - ($s | secs)) catch null) as $d
        | if $d == null then "none" else "\($d / 60 | floor)m\($d % 60)s" end end;
    def entry($ocp; $d; $snap; $tests; $note): {ocp: $ocp, digest: $d, snapshot: $snap, tests: $tests, note: $note};
    # Only the build Snapshots have the OCP version and the results of the scenarios.
    [.items[] | select(.metadata.labels["test.appstudio.openshift.io/type"] == "component")] as $snaps
    | [$digests[] | . as $d
       | ($snaps | map(select(any(.spec.components[]?; (.containerImage // "") | endswith("@" + $d))))
          | sort_by(.metadata.creationTimestamp) | last) as $snap
       | if $snap == null then
           {ok: false, lines: entry("unknown"; $d; "none"; []; "no build Snapshot found for this digest")}
         else
           ($snap.metadata.labels["appstudio.openshift.io/application"] // "") as $app
           | ($snap.metadata.annotations["test.appstudio.openshift.io/result-image-url"] // ""
              | capture("\\.ocp(?<v>[0-9]+\\.[0-9]+)$").v? // "?") as $ocp
           | ($snap.metadata.annotations["test.appstudio.openshift.io/status"] // "[]" | fromjson) as $status
           | [$scenarios[] | select(.app == $app and .ocp == $ocp)] as $mine
           | [$mine[] | . as $sc
              | ([$status[] | select(.scenario == $sc.name)] | first) as $r
              | if $r == null then {scenario: ($sc.name | safe), e2e: $sc.e2e, result: "NotRun", duration: "none", run: "none", url: "none"}
                else {scenario: ($sc.name | safe), e2e: $sc.e2e,
                  result: ($r.status | tostring | if test("^[A-Za-z]{1,24}$") then . else "?" end),
                  duration: dur($r.startTime; $r.completionTime), run: ($r.testPipelineRunName | safe),
                  url: "\($ui)/ns/\($ns)/applications/\($app | safe)/pipelineruns/\($r.testPipelineRunName | safe)"} end] as $tests
           | {ok: ($ocp != "?" and ($tests | all(.result == "TestPassed"))),
              lines: entry(($ocp | safe); $d; ($snap.metadata.name | safe); $tests;
                           if $ocp == "?" then "the OCP version is unknown, it is not in the result-image-url annotation"
                           elif ($mine | length) == 0 then "no test is defined for this OCP version" else "" end)}
         end]' <<<"$snapshots")

# The flaky and failing tests of every e2e run that has a PipelineRun name.
reruns='{}'
while IFS= read -r run; do
  [[ "$run" =~ ^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$ ]] || continue
  reruns=$(jq -c --arg run "$run" --argjson r "$(task_results "$run")" '. + {($run): $r}' <<<"$reruns")
done < <(jq -r '[.[].lines.tests[] | select(.e2e and .run != "none") | .run] | unique[]' <<<"$all")

result=$(jq -r --argjson reruns "$reruns" '
    # A space-separated TaskRun result as a YAML flow list; unknown when it was not read. The
    # tests of the step can write the results, so only test directories and the markers of the
    # pipeline are printed, at most 20, and anything else as "invalid". "..." ends a list that the
    # pipeline cut to fit the result size.
    def item: if test("^tests/[A-Za-z0-9._/-]+$") or test("^(e2e|e2e-sidecar|e2e-metadata-filters):[a-z-]+$")
      or test("^step:exit-[0-9]+$") or . == "..." then . else "invalid" end;
    def list($v): if $v == null then "unknown"
      else [$v | tostring | splits("\\s+") | select(length > 0) | item] as $l
        | "[" + ($l[:20] + (if ($l | length) > 20 then ["..."] else [] end) | join(", ")) + "]" end;
    def render($e):
      ["- ocp_version: \(if $e.ocp == "unknown" or $e.ocp == "?" then "unknown" else "v" + $e.ocp end)", "  digest: \($e.digest)", "  snapshot: \($e.snapshot)"]
      + (if ($e.tests | length) == 0 then ["  tests: []"] else
          ["  tests:"] + [$e.tests[] | "  - scenario: \(.scenario)", "    result: \(.result)",
            "    duration: \(.duration)", "    pipelinerun: \(.run)", "    url: \(.url)",
            (if .e2e and .run != "none" then ($reruns[.run] // {}) as $r
              | "    flaky_tests: \(list($r.flaky))", "    failing_tests: \(list($r.failing))" else empty end)] end)
      + (if $e.note == "" then [] else ["  note: \($e.note)"] end);
    "passed: \(all(.[]; .ok))", "fbc_results:", (.[] | render(.lines)[])' <<<"$all")

echo "$result"
flaky=$(awk '/^- ocp_version:/ { ocp = $3 }
     /^  - scenario:/ { scenario = $3 }
     /^    flaky_tests: \[.+\]$/ { print "  " ocp ": " scenario " = " substr($0, index($0, "[")) }' <<<"$result")
if [[ -n "$flaky" ]]; then
  echo "FLAKY - tests that failed and passed on a rerun:" >&2
  echo "$flaky" >&2
fi
if ! grep -q '^passed: true$' <<<"$result"; then
  echo "NOT READY - issues found:" >&2
  awk '/^- ocp_version:/ { ocp = $3 }
       /^  digest:/ { digest = $2 }
       /^  snapshot:/ { snap = $2 }
       /^  - scenario:/ { scenario = $3 }
       /^    result:/ { res = $2 }
       /^    url:/ { if (res != "TestPassed") { print "  " ocp ": " scenario " = " res; if ($2 != "none") print "    " $2 } }
       /^  note: no build Snapshot/ { print "  " ocp ": no build Snapshot found for " digest }
       /^  note: the OCP version is unknown/ { print "  " ocp ": no OCP version on Snapshot " snap " of " digest }' <<<"$result" >&2
  exit 1
fi
