#!/usr/bin/env bash
# Print the builds to run as a GitHub Actions output line: builds=["a","b"].
# Usage: plan.sh [BUILD] [CHANNEL]   CHANNEL defaults to main. Empty BUILD:
#                                    every builds/<name>/ that has pins for the
#                                    channel (names starting with _ are shared
#                                    files, not builds)
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

want="${1:-}"
channel="${2:-main}"
root="$(myusen::root)"
if [[ -n "$want" ]]; then
  dir="$(build::dir "$want")"
  [[ -f "$dir/pins-$channel.json" ]] || log::die "$want has no pins for $channel (builds/$want/pins-$channel.json)"
  list=("$want")
else
  list=()
  for d in "$root"/builds/*/; do
    b="$(basename "$d")"
    [[ "$b" == _* || ! -f "$d/build.conf" || ! -f "$d/pins-$channel.json" ]] && continue
    list+=("$b")
  done
fi
((${#list[@]})) || log::die "no builds for $channel"
printf 'builds=%s\n' "$(printf '%s\n' "${list[@]}" | jq -R . | jq -sc .)"
