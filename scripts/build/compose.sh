#!/usr/bin/env bash
# Compose the requested configuration of one build from its device and its
# features, without touching an OpenWrt tree:
#   devices/<device>/config, then for each feature in build.conf order its
#   config and packages.txt.
# Prints one line per symbol: SYMBOL<TAB>VALUE<TAB>SOURCE, VALUE `n` for
# "is not set". Two sources that set one symbol to different values stop the
# build (DESIGN §4: feature conflicts are caught after composing).
#
# Also checks that every feature can be used on the device's source tree and
# that the feeds it needs are pinned.
#
# Usage: compose.sh BUILD [PINS_JSON]   PINS_JSON: resolved pins (pins.sh);
#                                       resolved here when not given
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

# parse_config FILE SOURCE -> TSV. Accepts CONFIG_X=value, CONFIG_X=n and
# "# CONFIG_X is not set"; other comments and blank lines are skipped, and
# anything else is an error so a typo cannot pass silently.
compose::parse_config() {
  awk -v src="$2" -v file="$1" '
    /^[[:space:]]*$/ { next }
    /^# CONFIG_[A-Za-z0-9_+.-]+ is not set$/ { print $2 "\tn\t" src; next }
    /^#/ { next }
    /^CONFIG_[A-Za-z0-9_+.-]+=/ {
      i = index($0, "="); print substr($0, 1, i - 1) "\t" substr($0, i + 1) "\t" src; next }
    { printf "%s:%d: not a config line: %s\n", file, NR, $0 > "/dev/stderr"; bad = 1 }
    END { exit bad }' "$1"
}

# parse_packages FILE SOURCE -> TSV. `name` means =y, `name=m` APK only
# (the packages.txt meaning carried over from wxr5950-openwrt-nss).
compose::parse_packages() {
  awk -v src="$2" -v file="$1" '
    { sub(/#.*/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, "") }
    $0 == "" { next }
    /^[A-Za-z0-9][A-Za-z0-9+_.-]*(=[ym])?$/ {
      n = $0; m = "y"
      if (i = index($0, "=")) { n = substr($0, 1, i - 1); m = substr($0, i + 1) }
      print "CONFIG_PACKAGE_" n "\t" m "\t" src; next }
    { printf "%s:%d: not a package entry: %s\n", file, NR, $0 > "/dev/stderr"; bad = 1 }
    END { exit bad }' "$1"
}

compose::run() {
  local build="$1" pins="${2:-}" root device ddir tree feeds
  root="$(myusen::root)"
  device="$(build::device "$build")"
  ddir="$root/devices/$device"
  [[ -f "$ddir/device.conf" ]] || log::die "$build: device '$device' has no devices/$device/device.conf"
  tree="$(conf::require "$ddir/device.conf" TREE)"

  local tmp_pins=""
  if [[ -z "$pins" ]]; then
    tmp_pins="$(mktemp)"
    "$root/scripts/build/pins.sh" "$build" >"$tmp_pins"
    pins="$tmp_pins"
  fi
  local pinned_tree
  pinned_tree="$(jq -r '.tree.name' "$pins")"
  feeds=" $(jq -r '[.feeds[].name] | join(" ")' "$pins") "
  [[ -z "$tmp_pins" ]] || rm -f "$tmp_pins"
  [[ "$pinned_tree" == "$tree" ]] ||
    log::die "$build: devices/$device wants tree '$tree' but the pins give '$pinned_tree'"

  local out errors=0
  out="$(mktemp)"
  [[ -f "$ddir/config" ]] && compose::parse_config "$ddir/config" "devices/$device" >>"$out"

  local f fdir trees needs n
  while IFS= read -r f; do
    fdir="$root/features/$f"
    if [[ ! -f "$fdir/feature.conf" ]]; then
      log::error "$build: feature '$f' does not exist (no features/$f/feature.conf)"
      errors=1; continue
    fi
    trees=" $(conf::get "$fdir/feature.conf" TREES) "
    if [[ "$trees" != *" $tree "* ]]; then
      log::error "$build: feature '$f' cannot be used on tree '$tree' (TREES:$trees)"
      errors=1
    fi
    needs="$(conf::get "$fdir/feature.conf" NEEDS_FEEDS)"
    for n in $needs; do
      if [[ "$feeds" != *" $n "* ]]; then
        log::error "$build: feature '$f' needs feed '$n', which the pins do not have"
        errors=1
      fi
    done
    [[ -f "$fdir/config" ]] && { compose::parse_config "$fdir/config" "features/$f" >>"$out" || errors=1; }
    [[ -f "$fdir/packages.txt" ]] && { compose::parse_packages "$fdir/packages.txt" "features/$f" >>"$out" || errors=1; }
  done < <(build::features "$build")

  # Conflicts: one symbol, two values. Duplicates with the same value are fine
  # (two features may both want curl).
  if ! awk -F'\t' '
      { if (($1 in val) && val[$1] != $2) {
          printf "conflict: %s=%s (%s) vs %s=%s (%s)\n", $1, val[$1], from[$1], $1, $2, $3 > "/dev/stderr"; bad = 1 }
        else if (!($1 in val)) { val[$1] = $2; from[$1] = $3; order[++k] = $1 } }
      END { exit bad }' "$out"; then
    errors=1
  fi
  if ((errors)); then
    rm -f "$out"
    log::die "$build: composing the configuration failed"
  fi
  # First occurrence of each symbol, in source order.
  awk -F'\t' '!seen[$1]++' "$out"
  rm -f "$out"
}

# render TSV -> .config lines
compose::render() {
  awk -F'\t' '$2 == "n" { print "# " $1 " is not set"; next } { print $1 "=" $2 }' "$1"
}

main() {
  if [[ "${1:-}" == "--render" ]]; then compose::render "$2"; return; fi
  [[ $# -ge 1 ]] || log::die "usage: compose.sh BUILD [PINS_JSON] | --render TSV"
  compose::run "$@"
}

main "$@"
