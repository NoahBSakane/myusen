# shellcheck shell=bash
# Shared helpers for the build and check scripts. Source this file; do not run it.
# SPDX-License-Identifier: MIT

log::info() { printf '[info] %s\n' "$*" >&2; }
log::warn() {
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then printf '::warning::%s\n' "$*" >&2; else printf '[warn] %s\n' "$*" >&2; fi
}
log::error() {
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then printf '::error::%s\n' "$*" >&2; else printf '[error] %s\n' "$*" >&2; fi
}
log::die() { log::error "$*"; exit 1; }

# Repository root (the directory holding features/, devices/, builds/),
# resolved once when this file is sourced: BASH_SOURCE can be a relative
# path, which stops working once a script changes directory.
MYUSEN_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
myusen::root() { printf '%s\n' "$MYUSEN_ROOT"; }

# conf::get FILE KEY -> value of `KEY=value` (last one wins). Lines starting with
# `#` and blank lines are ignored. Values are taken literally: no quoting, no
# expansion, so a conf file can never run code.
conf::get() {
  local file="$1" key="$2"
  [[ -f "$file" ]] || log::die "$file not found"
  awk -v k="$key" '
    /^[[:space:]]*(#|$)/ { next }
    { i = index($0, "="); if (i == 0) next
      name = substr($0, 1, i - 1); gsub(/[[:space:]]/, "", name)
      if (name == k) { v = substr($0, i + 1); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); out = v; found = 1 } }
    END { if (found) print out }' "$file"
}

# conf::require FILE KEY -> like conf::get, but a missing or empty key is fatal.
conf::require() {
  local v
  v="$(conf::get "$1" "$2")"
  [[ -n "$v" ]] || log::die "$1: $2 is not set"
  printf '%s\n' "$v"
}

# build::dir NAME -> builds/NAME, which must hold build.conf.
build::dir() {
  local root dir
  root="$(myusen::root)"
  dir="$root/builds/$1"
  [[ -f "$dir/build.conf" ]] || log::die "unknown build '$1' (no builds/$1/build.conf)"
  printf '%s\n' "$dir"
}

# build::features NAME -> one feature name per line, in build.conf order.
build::features() {
  local dir
  dir="$(build::dir "$1")"
  conf::get "$dir/build.conf" FEATURES | tr ' ' '\n' | sed '/^$/d'
}

# build::is_input_script PATH -> true for a script that shapes an image or
# decides whether it may be released. The others under scripts/build/ only
# choose what to build or tidy the releases. A new script counts as an input
# until it is listed here.
build::is_input_script() {
  case "$1" in
    scripts/build/affected.sh | scripts/build/changed.sh | scripts/build/fingerprint.sh | \
      scripts/build/plan.sh | scripts/build/prune.sh) return 1 ;;
    scripts/build/* | scripts/lib/* | scripts/check/config.sh | scripts/check/image.sh) return 0 ;;
    *) return 1 ;;
  esac
}

# build::device NAME -> the devices/<device> name of the build.
build::device() { conf::require "$(build::dir "$1")/build.conf" DEVICE; }
