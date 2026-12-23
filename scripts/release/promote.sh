#!/usr/bin/env bash
# Promote eligible main releases to sealed (DESIGN §3): the newest main
# release of each build that is LAG_DAYS old and has had no Issue filed since
# it was published, while no Issue is open (an open Issue blocks every build,
# including releases made after it; as decided by candidate.sh), is copied as
# a sealed release with the same assets
# (no rebuild, same bytes and attestations). Old sealed releases beyond the
# newest 3 are removed. The builds are independent: one that cannot be promoted
# does not hold back the others, but the run fails at the end.
#
# Usage: promote.sh [BUILD...]    needs GH_TOKEN and GITHUB_REPOSITORY
#   no BUILD: every builds/<name>/ that has pins-main.json
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

ROOT="$(myusen::root)"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

summary() {
  log::info "$*"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then printf '%s\n' "$*" >>"$GITHUB_STEP_SUMMARY"; fi
}

builds=("$@")
if ((${#builds[@]} == 0)); then
  mapfile -t builds < <(find "$ROOT/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' |
    LC_ALL=C sort | while IFS= read -r b; do [[ -f "$ROOT/builds/$b/pins-main.json" ]] && printf '%s\n' "$b"; done)
fi

# promote_one BUILD MAIN_TAG SEALED_TAG: copy one main release. Every step is
# checked here, because errexit is off in a function whose result is tested.
promote_one() {
  local b="$1" main_tag="$2" sealed_tag="$3" d="$work/$1" target
  mkdir -p "$d/assets"
  gh release download "$main_tag" --repo "$repo" --dir "$d/assets" ||
    { log::error "$b: could not download $main_tag"; return 1; }
  (cd "$d/assets" && sha256sum -c --quiet sha256sums >/dev/null) ||
    { log::error "$b: $main_tag does not match its sha256sums"; return 1; }
  gh api "repos/$repo/releases/tags/$main_tag" >"$d/release.json" ||
    { log::error "$b: could not read $main_tag"; return 1; }
  # Releases made before the lab channel have no "(main)" in their heading.
  jq -r .body "$d/release.json" | awk -v b="$b" \
    'NR == 1 && ($0 == "## " b || $0 == "## " b "(main)") { $0 = "## " b "(sealed)" } { print }' >"$d/notes.md" || return 1
  target="$(jq -er .target_commitish "$d/release.json")" || return 1
  if ! gh release create "$sealed_tag" --repo "$repo" --target "$target" --title "$b sealed $(date -u +%F)" \
    --notes-file "$d/notes.md" "$d/assets"/*; then
    gh release delete "$sealed_tag" --repo "$repo" --yes --cleanup-tag || true
    log::error "$b: could not publish $sealed_tag"
    return 1
  fi
}

promoted=0
failed=()
for b in "${builds[@]}"; do
  if ! decision="$("$ROOT/scripts/release/candidate.sh" "$repo" "$b")"; then
    summary "- $b: 昇格の判定ができなかった"
    failed+=("$b")
    continue
  fi
  status="$(jq -r .status <<<"$decision")"
  case "$status" in
    none)
      log::info "$b: no main release is $(( ${LAG_DAYS:-7} )) days old yet" ;;
    blocked)
      summary "- $b: 昇格しない($(jq -r .main_tag <<<"$decision"): $(jq -r .reason <<<"$decision"))" ;;
    done)
      log::info "$b: $(jq -r .sealed_tag <<<"$decision") is already sealed" ;;
    promote)
      main_tag="$(jq -r .main_tag <<<"$decision")"
      sealed_tag="$(jq -r .sealed_tag <<<"$decision")"
      log::info "$b: promoting $main_tag -> $sealed_tag"
      if ! promote_one "$b" "$main_tag" "$sealed_tag"; then
        summary "- $b: $main_tag を昇格できなかった"
        failed+=("$b")
        continue
      fi
      summary "- $b: $main_tag を $sealed_tag に昇格"
      promoted=$((promoted + 1))
      ;;
    *)
      log::die "$b: unknown candidate status: $status" ;;
  esac
  if [[ "$status" == promote || "$status" == "done" ]]; then
    if ! GITHUB_REPOSITORY="$repo" "$ROOT/scripts/build/prune.sh" "$b-sealed-" 3; then
      summary "- $b: 古い sealed リリースを片付けられなかった"
      failed+=("$b")
      continue
    fi
  fi
done
log::info "promoted $promoted build(s)"
((${#failed[@]} == 0)) || log::die "not promoted: ${failed[*]}"
