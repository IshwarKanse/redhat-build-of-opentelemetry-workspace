#!/bin/bash
set -euo pipefail

VERSION="${1:?Usage: $0 <rhosdt-version> (e.g. 0.158) [commit-sha]}"
# Optional upstream commit SHA (full or short): lists the FBC images pinned to that
# commit via the __g<short-sha> tag suffix instead of the latest floating build.
COMMIT="${2:-}"
COMMIT="${COMMIT:0:7}"
REPO="quay.io/redhat-user-workloads/ocp-art-tenant/art-fbc"
API="https://quay.io/api/v1/repository/redhat-user-workloads/ocp-art-tenant/art-fbc/tag/"

# Quay pages the tag list. Request active tags only: expired entries from earlier builds keep the
# same name as the live tag, so reading them could pick a stale digest for a floating tag.
# Each rebuild adds commit-pinned tags (__c…, __g…) that stay active, so the full listing can
# grow to thousands of entries.  In default (floating-tag) mode, filter per-page and stop after
# 2 consecutive pages with no matches — floating tags are near the front.  In commit mode, use
# server-side filtering (like:__g<sha>) so Quay returns only the relevant tags and paginate
# until exhaustion.
list_tags() {
  local page=1 resp matched empty_streak=0
  local tag_re filter
  if [[ -z "$COMMIT" ]]; then
    tag_re="^rhosdt-[0-9.]+__v[0-9.]+__opentelemetry-rhel9-operator$"
    filter="like:rhosdt-${VERSION}"
  else
    tag_re="__g${COMMIT}$"
    filter="like:__g${COMMIT}"
  fi
  while :; do
    resp=$(curl -sf "${API}?onlyActiveTags=true&filter_tag_name=${filter}&limit=100&page=${page}")
    matched=$(jq -c --arg v "$VERSION" --arg re "$tag_re" \
      '[.tags[] | select(.name | startswith("rhosdt-" + $v + "__v")) | select(.name | test($re))]' <<<"$resp")
    jq -c '.[]' <<<"$matched"
    if [[ "$(jq 'length' <<<"$matched")" -eq 0 ]]; then
      empty_streak=$((empty_streak + 1))
      [[ -n "$COMMIT" || $empty_streak -lt 2 ]] || { echo "NOTE: stopped after ${page} pages (more available on Quay)" >&2; break; }
    else
      empty_streak=0
    fi
    [[ "$(jq -r '.has_additional' <<<"$resp")" == "true" ]] || break
    page=$((page + 1))
  done
}

images_yaml=$(list_tags \
  | jq -r '[.name, .manifest_digest, .last_modified] | @tsv' \
  | sort -u -t'	' -k1,1 \
  | sort -t_ -k3 -V \
  | while IFS=$'\t' read -r tag digest last_modified; do
      ocp="${tag#*__}" && ocp="${ocp%%__*}"

      bundle_pullspec=""
      commit_url=""
      nvr=""
      if labels=$(skopeo inspect --no-tags --override-os linux --override-arch amd64 "docker://${REPO}@${digest}" 2>/dev/null); then
        bundle_pullspec=$(jq -r '.Labels["com.redhat.art.bundle.pullspec"] // empty' <<<"$labels")
        source_repo=$(jq -r '.Labels["io.openshift.build.source-location"] // empty' <<<"$labels")
        vcs_ref=$(jq -r '.Labels["io.openshift.build.commit.id"] // empty' <<<"$labels")
        if [[ -n "$source_repo" && -n "$vcs_ref" ]]; then
          commit_url="${source_repo}/commit/${vcs_ref}"
        fi
        if [[ -n "$COMMIT" && -n "$vcs_ref" && "$vcs_ref" != "$COMMIT"* ]]; then
          echo "WARNING: tag ${tag} is pinned to ${COMMIT} but the image reports commit ${vcs_ref}" >&2
        fi
        nvr=$(jq -r '.Labels["com.redhat.art.nvr"] // empty' <<<"$labels")
      fi

      echo "- ocp_version: ${ocp}"
      echo "  tag: ${tag}"
      echo "  digest: ${digest}"
      echo "  created: ${last_modified}"
      echo "  image: ${REPO}:${tag}"
      echo "  image_by_digest: ${REPO}@${digest}"
      if [[ -n "$bundle_pullspec" ]]; then
        echo "  bundle_pullspec: ${bundle_pullspec}"
      fi
      if [[ -n "$commit_url" ]]; then
        echo "  commit_url: ${commit_url}"
      fi
      if [[ -n "$nvr" ]]; then
        echo "  nvr: ${nvr}"
      fi
    done)

if [[ -z "$(echo "$images_yaml" | grep '^  tag:')" ]]; then
  echo "ERROR: no FBC images found for rhosdt-${VERSION}${COMMIT:+ built from commit ${COMMIT}}" >&2
  exit 1
fi

bundle_pullspecs=$(echo "$images_yaml" | { grep 'bundle_pullspec:' || true; } | awk '{print $2}' | sort -u)
num_bundles=$(echo "$bundle_pullspecs" | grep -c . || true)
if [[ "$num_bundles" -eq 0 ]]; then
  echo "ERROR: no bundle_pullspec label found in any image (requires art-tools with com.redhat.art.bundle.pullspec support)" >&2
  exit 1
elif [[ "$num_bundles" -gt 1 ]]; then
  echo "ERROR: not all FBC images contain the same bundle build:" >&2
  echo "$images_yaml" | grep -E '(ocp_version|image_by_digest|bundle_pullspec|commit_url|nvr):' \
    | sed 's/^  //' \
    | awk '/^ocp_version:/ { if (NR>1) print ""; print "- " $0; next } { print "  " $0 }' >&2
  exit 1
fi

pullspecs=$(echo "$images_yaml" | grep 'image_by_digest:' | awk '{print $2}' | paste -sd, -)

echo "rhosdt_version: '${VERSION}'"
echo "pullspecs: '${pullspecs}'"
echo "fbc_images:"
echo "$images_yaml"
