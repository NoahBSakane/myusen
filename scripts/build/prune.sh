#!/usr/bin/env bash
# Keep the newest KEEP releases whose tag starts with PREFIX and delete the
# rest with their tags (DESIGN §9: main and sealed keep 3 generations each).
# Usage: prune.sh PREFIX [KEEP]    needs GH_TOKEN and GITHUB_REPOSITORY
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

prefix="${1:?usage: prune.sh PREFIX [KEEP]}"
keep="${2:-3}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"

mapfile -t old < <(gh api --paginate "repos/$repo/releases?per_page=100" \
  --jq ".[] | select(.draft | not) | select(.tag_name | startswith(\"$prefix\")) | [.created_at, .id, .tag_name] | @tsv" |
  sort -r | tail -n +"$((keep + 1))")
for line in "${old[@]}"; do
  IFS=$'\t' read -r _ id tag <<<"$line"
  log::info "deleting release $tag"
  gh api -X DELETE "repos/$repo/releases/$id"
  gh api -X DELETE "repos/$repo/git/refs/tags/$tag" || log::warn "tag $tag was already gone"
done
log::info "kept the newest $keep releases of $prefix (deleted ${#old[@]})"
