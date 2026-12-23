#!/usr/bin/env bash
# Print the builds affected by a change, as a GitHub Actions output line:
# builds=["a","b"]. The paths changed between BASE and HEAD are mapped to the
# builds of CHANNEL (default main): a feature to the builds that use it, a
# device to the builds of that device, a build's own directory to that build,
# a shared feeds file to the builds that include it, and the scripts and the
# workflow that shape the images to every build. Documentation, the pins of
# other channels, the watch, the pages and the tests affect no build.
#
# Usage: affected.sh BASE HEAD [CHANNEL]
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 2 ]] || log::die "usage: affected.sh BASE HEAD [CHANNEL]"
base="$1"
head="$2"
channel="${3:-main}"
ROOT="$(myusen::root)"

mapfile -t changed < <(git -C "$ROOT" diff --no-renames --name-only "$base...$head")
mapfile -t all < <(find "$ROOT/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' |
  LC_ALL=C sort | while IFS= read -r b; do
    if [[ -f "$ROOT/builds/$b/build.conf" && -f "$ROOT/builds/$b/pins-$channel.json" ]]; then printf '%s\n' "$b"; fi
  done)
declare -A hit=()
for b in "${all[@]}"; do hit[$b]=0; done

for p in "${changed[@]}"; do
  if build::is_input_script "$p"; then
    for b in "${all[@]}"; do hit[$b]=1; done
    continue
  fi
  case "$p" in
    .github/workflows/build.yml)
      for b in "${all[@]}"; do hit[$b]=1; done
      ;;
    builds/_shared/*)
      shared="${p#builds/}"
      for b in "${all[@]}"; do
        if jq -e --arg s "$shared" '(.shared // []) | index($s) != null' "$ROOT/builds/$b/pins-$channel.json" >/dev/null; then
          hit[$b]=1
        fi
      done
      ;;
    features/*)
      feature="${p#features/}"
      feature="${feature%%/*}"
      for b in "${all[@]}"; do
        if grep -qxF "$feature" <<<"$(build::features "$b")"; then hit[$b]=1; fi
      done
      ;;
    devices/*)
      [[ "$p" == */TESTING.md ]] && continue
      device="${p#devices/}"
      device="${device%%/*}"
      for b in "${all[@]}"; do
        if [[ "$(build::device "$b")" == "$device" ]]; then hit[$b]=1; fi
      done
      ;;
    builds/*)
      [[ "$p" == */pins-*.json && "$p" != */"pins-$channel.json" ]] && continue
      rest="${p#builds/}"
      b="${rest%%/*}"
      if [[ -f "$ROOT/builds/$b/build.conf" && -f "$ROOT/builds/$b/pins-$channel.json" ]]; then hit[$b]=1; fi
      ;;
  esac
done

affected=()
for b in "${all[@]}"; do
  if [[ "${hit[$b]}" == 1 ]]; then affected+=("$b"); fi
done
if ((${#affected[@]})); then
  json="$(printf '%s\n' "${affected[@]}" | jq -R . | jq -sc .)"
else
  json='[]'
fi
printf 'builds=%s\n' "$json"
