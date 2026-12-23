#!/usr/bin/env bash
# Keep the newest KEEP releases whose tag starts with PREFIX and delete the
# rest with their tags (DESIGN §9: every channel keeps 3 generations). With
# --retain-days N, releases younger than N days are kept as well: main uses
# this so that a release can still be promoted to sealed after the 7-day lag
# even when newer main releases came out meanwhile. Newest goes by the time in
# the tag: a release's created_at is the date of its commit, which in umusen is
# the same for all of them.
# Usage: prune.sh [--retain-days N] PREFIX [KEEP]    needs GH_TOKEN and GITHUB_REPOSITORY
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

retain_days=0
if [[ "${1:-}" == --retain-days ]]; then
  [[ $# -ge 2 ]] || log::die "usage: prune.sh [--retain-days N] PREFIX [KEEP]"
  retain_days="$2"
  [[ "$retain_days" =~ ^[0-9]+$ ]] || log::die "--retain-days needs a whole number: $retain_days"
  shift 2
fi
prefix="${1:?usage: prune.sh [--retain-days N] PREFIX [KEEP]}"
keep="${2:-3}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"

now="${NOW_EPOCH:-$(date -u +%s)}"
cutoff=$(( now - retain_days * 86400 ))
stamp_re='([0-9]{8}T[0-9]{6}Z)-[0-9]+$'
old=()
i=0
while IFS=$'\t' read -r tag id; do
  i=$((i + 1))
  if ((i <= keep)); then continue; fi
  if ((retain_days > 0)) && [[ "$tag" =~ $stamp_re ]]; then
    stamp="${BASH_REMATCH[1]}"
    epoch="$(date -u -d "${stamp:0:4}-${stamp:4:2}-${stamp:6:2} ${stamp:9:2}:${stamp:11:2}:${stamp:13:2}" +%s)"
    if ((epoch >= cutoff)); then continue; fi
  fi
  old+=("$tag"$'\t'"$id")
done < <(gh api --paginate "repos/$repo/releases?per_page=100" \
  --jq ".[] | select(.draft | not) | select(.tag_name | startswith(\"$prefix\")) | [.tag_name, .id] | @tsv" |
  LC_ALL=C sort -r)

for line in "${old[@]}"; do
  IFS=$'\t' read -r tag id <<<"$line"
  log::info "deleting release $tag"
  gh api -X DELETE "repos/$repo/releases/$id"
  gh api -X DELETE "repos/$repo/git/refs/tags/$tag" || log::warn "tag $tag was already gone"
done
log::info "kept the newest $keep releases of $prefix plus those younger than $retain_days days (deleted ${#old[@]})"
