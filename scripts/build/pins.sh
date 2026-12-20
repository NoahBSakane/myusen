#!/usr/bin/env bash
# Resolve the pins of one build into a single JSON document (pins-used.json):
# the source tree and every feed, each at a commit SHA. Shared files listed
# under "shared" come first; a feed of the same name in the build's own file
# replaces the shared one (so a fork can stand in for an OpenWrt feed).
#
# Usage: pins.sh BUILD [CHANNEL]       CHANNEL defaults to main
#        pins.sh --feeds-conf FILE      print feeds.conf lines for a resolved file
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

SHA_RE='^[0-9a-f]{40}$'

pins::feeds_conf() {
  # src-git NAME URL^SHA pins the feed to the commit; `scripts/feeds update`
  # clones and checks that commit out.
  jq -r '.feeds[] | "src-git \(.name) \(.repo)^\(.sha)"' "$1"
}

pins::resolve() {
  local build="$1" channel="${2:-main}" dir file root
  dir="$(build::dir "$build")"
  root="$(myusen::root)"
  file="$dir/pins-$channel.json"
  [[ -f "$file" ]] || log::die "$file not found"

  local shared=()
  mapfile -t shared < <(jq -r '.shared // [] | .[]' "$file")
  local docs=()
  for s in "${shared[@]}"; do
    [[ -f "$root/builds/$s" ]] || log::die "$file: shared file builds/$s not found"
    docs+=("$root/builds/$s")
  done
  docs+=("$file")

  jq -s --arg build "$build" --arg channel "$channel" '
    (map(.feeds // []) | add) as $all
    | {
        build: $build,
        channel: $channel,
        tree: (last.tree),
        feeds: (reduce $all[] as $f ([]; map(select(.name != $f.name)) + [$f]))
      }' "${docs[@]}" >"${TMPDIR:-/tmp}/pins.$$"

  # Every entry has to be a full SHA: a branch name would make the build
  # irreproducible without anyone noticing.
  local bad
  bad="$(jq -r --arg re "$SHA_RE" '
    ([.tree] + .feeds)[] | select((.sha // "") | test($re) | not) | .name' "${TMPDIR:-/tmp}/pins.$$")"
  if [[ -n "$bad" ]]; then
    rm -f "${TMPDIR:-/tmp}/pins.$$"
    log::die "$build: not pinned to a full commit SHA: $(tr '\n' ' ' <<<"$bad")"
  fi
  cat "${TMPDIR:-/tmp}/pins.$$"
  rm -f "${TMPDIR:-/tmp}/pins.$$"
}

main() {
  if [[ "${1:-}" == "--feeds-conf" ]]; then
    pins::feeds_conf "$2"
    return
  fi
  [[ $# -ge 1 ]] || log::die "usage: pins.sh BUILD [CHANNEL]"
  pins::resolve "$@"
}

main "$@"
