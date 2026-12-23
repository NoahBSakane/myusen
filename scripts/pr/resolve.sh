#!/usr/bin/env bash
# Resolve a pull request for a dispatched PR Build. The pull request has to be
# open, not a draft, based on main in the same repository, with a full commit
# SHA as its head. Anything else cannot be built automatically and fails.
#
# Prints the GitHub Actions output lines number=<n>, head=<sha>, head_ref=<ref>
# and base=<sha>.
#
# Usage: resolve.sh REPO PR    needs GH_TOKEN
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 2 ]] || log::die "usage: resolve.sh REPO PR"
repo="$1" pr="$2"

[[ "$pr" =~ ^[0-9]+$ ]] || log::die "pull request number is not a number: $pr"

info="$(gh api "repos/$repo/pulls/$pr")"
if ! jq -e --arg repo "$repo" '
  .state == "open" and (.draft | not)
  and .head.repo.full_name == $repo
  and .base.repo.full_name == $repo and .base.ref == "main"
  and (.head.sha | test("^[0-9a-f]{40}$"))' <<<"$info" >/dev/null; then
  log::die "pull request #$pr cannot be built automatically (closed, draft, fork, other repository or not based on main)"
fi

printf 'number=%s\nhead=%s\nhead_ref=%s\nbase=%s\n' \
  "$pr" "$(jq -r .head.sha <<<"$info")" "$(jq -r .head.ref <<<"$info")" "$(jq -r .base.sha <<<"$info")"
