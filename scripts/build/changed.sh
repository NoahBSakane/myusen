#!/usr/bin/env bash
# Print the builds whose inputs differ from their newest main release, as a
# GitHub Actions output line: builds=["a","b"]. A build without a main
# release, or whose release has no build-inputs.json (made before the
# fingerprint existed), counts as changed. Any API failure stops the run, so
# that a hiccup never silently skips a build.
# Usage: changed.sh    needs GH_TOKEN and GITHUB_REPOSITORY
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

ROOT="$(myusen::root)"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gh api --paginate --slurp "repos/$repo/releases?per_page=100" >"$work/pages.json"
jq 'add // []' "$work/pages.json" >"$work/releases.json"

changing=()
while IFS= read -r b; do
  [[ -f "$ROOT/builds/$b/pins-main.json" ]] || continue
  # Newest by the UTC stamp and run id in the tag (created_at is the date of
  # the commit, not of the release).
  tag="$(jq -r --arg b "$b" '
    [.[] | select(.draft | not) | select(.tag_name | startswith($b + "-main-"))
     | select((.tag_name | ltrimstr($b + "-main-")) | test("^[0-9]{8}T[0-9]{6}Z-[0-9]+$"))]
    | sort_by(.tag_name | ltrimstr($b + "-main-") | capture("^(?<s>[0-9]{8}T[0-9]{6}Z)-(?<r>[0-9]+)$") | [.s, (.r | tonumber)])
    | last | .tag_name // empty' "$work/releases.json")"
  if [[ -z "$tag" ]]; then
    log::info "$b: no main release yet; build"
    changing+=("$b")
    continue
  fi
  # The digest is the field collect.sh wrote into the file build-inputs.json,
  # not the checksum GitHub keeps of the asset: download the file and read it.
  id="$(jq -r --arg t "$tag" '
    .[] | select(.tag_name == $t) | .assets[]? | select(.name == "build-inputs.json") | .id' "$work/releases.json" | head -n1)"
  remote=""
  if [[ -n "$id" ]]; then
    gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" >"$work/build-inputs.json"
    remote="$(jq -r '.digest // empty' "$work/build-inputs.json" 2>/dev/null || true)"
  fi
  if [[ ! "$remote" =~ ^[0-9a-f]{64}$ ]]; then
    log::info "$b: $tag has no usable build-inputs.json; build"
    changing+=("$b")
    continue
  fi
  local_digest="$("$ROOT/scripts/build/fingerprint.sh" "$b" main)"
  if [[ "$remote" == "$local_digest" ]]; then
    log::info "$b: unchanged since $tag"
  else
    log::info "$b: changed since $tag; build"
    changing+=("$b")
  fi
done < <(find "$ROOT/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | LC_ALL=C sort)

if ((${#changing[@]})); then
  json="$(printf '%s\n' "${changing[@]}" | jq -R . | jq -sc .)"
else
  json='[]'
fi
printf 'builds=%s\n' "$json"
