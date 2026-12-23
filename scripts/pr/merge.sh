#!/usr/bin/env bash
# Put a tested pull request into its base branch by moving the branch forward
# to HEAD_SHA. No merge commit is made: what lands is exactly the commit that
# was built, under its own author. When the base branch has moved on, GitHub
# refuses the update and this fails; the pull request then has to be rebased
# and is built again.
#
# Prints merged=true or merged=false (GitHub Actions output lines). false: the
# pull request was closed, turned into a draft or got new commits meanwhile.
#
# Usage: merge.sh REPO PR HEAD_SHA    needs GH_TOKEN
#   MERGE_WAIT  seconds between looks at the pull request (default 5)
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 3 ]] || log::die "usage: merge.sh REPO PR HEAD_SHA"
repo="$1" pr="$2" head="$3"

info="$(gh api "repos/$repo/pulls/$pr")"
if ! jq -e --arg head "$head" --arg repo "$repo" '
    .state == "open" and (.draft | not) and .head.sha == $head
    and .base.ref == "main"
    and .base.repo.full_name == $repo and .head.repo.full_name == $repo' <<<"$info" >/dev/null; then
  log::warn "#$pr is no longer open, ready for main in $repo at $head; not merged"
  echo "merged=false"
  exit 0
fi
base="$(jq -r .base.ref <<<"$info")"
branch="$(jq -r .head.ref <<<"$info")"

gh api -X PATCH "repos/$repo/git/refs/heads/$base" -f "sha=$head" -F force=false >/dev/null ||
  log::die "$base cannot be moved forward to $head; rebase #$pr onto $base"
log::info "$base is now at $head"
echo "merged=true"

# GitHub marks the pull request as merged a moment later. Its branch goes
# only after that: deleted earlier, the pull request would read as closed.
for ((i = 0; i < 24; i++)); do
  if [[ "$(gh api "repos/$repo/pulls/$pr" | jq -r .merged)" == true ]]; then
    gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null || log::warn "could not delete $branch"
    exit 0
  fi
  sleep "${MERGE_WAIT:-5}"
done
log::warn "#$pr is not marked as merged yet; $branch was left in place"
