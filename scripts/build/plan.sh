#!/usr/bin/env bash
# Print the builds to run as a GitHub Actions output line: builds=["a","b"].
# Usage: plan.sh [BUILD]   empty: every builds/<name>/ (names starting with _
#                          are shared files, not builds)
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

want="${1:-}"
root="$(myusen::root)"
if [[ -n "$want" ]]; then
  build::dir "$want" >/dev/null
  list=("$want")
else
  list=()
  for d in "$root"/builds/*/; do
    b="$(basename "$d")"
    [[ "$b" == _* || ! -f "$d/build.conf" ]] && continue
    list+=("$b")
  done
fi
((${#list[@]})) || log::die "no builds"
printf 'builds=%s\n' "$(printf '%s\n' "${list[@]}" | jq -R . | jq -sc .)"
