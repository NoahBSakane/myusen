#!/usr/bin/env bash
# Post the watch's report: public.md into one Issue of REPO (created once,
# then edited), private.md (S and advisories) into one Issue of PRIVATE_REPO.
# Without PRIVATE_REPO, the private report goes to REPO only while REPO is
# private; on a public REPO it is held back and only its count is logged.
# The state file keeps the Issue numbers.
# With --private-only, REPO is the private destination itself (a private
# repository running the watch with its own token, watch-private.yml) and
# public.md is not posted.
#
# Usage: notify.sh [--private-only] OUT_DIR REPO [PRIVATE_REPO]
#   OUT_DIR from watch.sh; its state.json is updated in place.
#   GH_TOKEN for REPO; PRIVATE_GH_TOKEN for PRIVATE_REPO (defaults to GH_TOKEN).
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

private_only=false
if [[ "${1:-}" == --private-only ]]; then private_only=true; shift; fi
[[ $# -ge 2 ]] || log::die "usage: notify.sh [--private-only] OUT_DIR REPO [PRIVATE_REPO]"
out="$1" repo="$2" private_repo="${3:-}"
PUBLIC_TITLE="[watch] 上流の変化"
PRIVATE_TITLE="[watch] セキュリティ(S)と勧告"

# post TOKEN REPO TITLE BODY_FILE NUMBER -> prints the Issue number
post() {
  local token="$1" r="$2" title="$3" body="$4" number="$5"
  if [[ -z "$number" || "$number" == null ]]; then
    number="$(GH_TOKEN="$token" gh api "repos/$r/issues?state=all&per_page=100" \
      --jq "[.[] | select(.title == \"$title\" and (has(\"pull_request\") | not))][0].number // empty" 2>/dev/null || true)"
  fi
  if [[ -z "$number" ]]; then
    jq -n --arg t "$title" --rawfile b "$body" '{title: $t, body: $b}' \
      | GH_TOKEN="$token" gh api "repos/$r/issues" --input - --jq .number
  else
    jq -n --arg t "$title" --rawfile b "$body" '{title: $t, body: $b, state: "open"}' \
      | GH_TOKEN="$token" gh api -X PATCH "repos/$r/issues/$number" --input - --jq .number
  fi
}

state="$out/state.json"
pub_no="$(jq -r '.public_issue // empty' "$state")"
if $private_only; then
  [[ -z "$private_repo" ]] || log::die "--private-only takes no PRIVATE_REPO"
  [[ "$(gh api "repos/$repo" --jq .private)" == true ]] || log::die "--private-only: $repo is not private"
else
  pub_no="$(post "$GH_TOKEN" "$repo" "$PUBLIC_TITLE" "$out/public.md" "$pub_no")"
  log::info "public report: $repo#$pub_no"
fi

priv_no="$(jq -r '.private_issue // empty' "$state")"
if [[ -s "$out/private.md" ]]; then
  if [[ -n "$private_repo" ]]; then
    priv_no="$(post "${PRIVATE_GH_TOKEN:-$GH_TOKEN}" "$private_repo" "$PRIVATE_TITLE" "$out/private.md" "$priv_no")"
    log::info "private report: $private_repo#$priv_no"
  elif [[ "$(gh api "repos/$repo" --jq .private)" == true ]]; then
    priv_no="$(post "$GH_TOKEN" "$repo" "$PRIVATE_TITLE" "$out/private.md" "$priv_no")"
    log::info "private report: $repo#$priv_no (the repository is private)"
  else
    log::warn "$(head -n1 "$out/private.md" | cut -c1-80) Not posted: no private destination is set."
  fi
fi
jq --arg p "$pub_no" --arg q "$priv_no" '.public_issue = ($p | tonumber? // null) | .private_issue = ($q | tonumber? // null)' \
  "$state" >"$state.new" && mv "$state.new" "$state"
