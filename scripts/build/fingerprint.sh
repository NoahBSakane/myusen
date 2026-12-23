#!/usr/bin/env bash
# Print the fingerprint of the inputs of one build. The daily build uses it
# to tell whether a build has changed since its last main release: it covers
# the resolved pins (tree and feeds), the build's own config, the device and
# feature files the build uses (with their executable bit), and the scripts
# and the workflow that shape the image. Documentation, the comment lines of
# the workflow (a line whose first non-blank character is #) and the files of
# other builds are left out.
#
# Usage: fingerprint.sh BUILD [CHANNEL] [PINS_JSON]
#   CHANNEL defaults to main. PINS_JSON is a resolved pins file (pins.sh);
#   it is resolved here when not given.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 1 ]] || log::die "usage: fingerprint.sh BUILD [CHANNEL] [PINS_JSON]"
BUILD="$1"
CHANNEL="${2:-main}"
PINS="${3:-}"
ROOT="$(myusen::root)"
DEVICE="$(build::device "$BUILD")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
if [[ -z "$PINS" ]]; then
  "$ROOT/scripts/build/pins.sh" "$BUILD" "$CHANNEL" >"$work/pins.json"
  PINS="$work/pins.json"
fi

# list_tree DIR: every file and symlink under DIR, as paths relative to ROOT.
list_tree() {
  local dir="$1"
  [[ -d "$dir" ]] || return 0
  find "$dir" \( -type f -o -type l \) -print | LC_ALL=C sort | while IFS= read -r f; do
    printf '%s\n' "${f#"$ROOT"/}"
  done >>"$work/files"
}

: >"$work/files"
printf 'builds/%s/build.conf\n' "$BUILD" >>"$work/files"
list_tree "$ROOT/devices/$DEVICE"
while IFS= read -r feature; do
  list_tree "$ROOT/features/$feature"
done < <(build::features "$BUILD")
for f in "$ROOT"/scripts/build/*.sh "$ROOT"/scripts/lib/* \
  "$ROOT/scripts/check/config.sh" "$ROOT/scripts/check/image.sh" \
  "$ROOT/.github/workflows/build.yml"; do
  rel="${f#"$ROOT"/}"
  if [[ -f "$f" ]] && { [[ "$rel" == .github/* ]] || build::is_input_script "$rel"; }; then
    printf '%s\n' "$rel" >>"$work/files"
  fi
done

# TESTING.md is the device's test log, not an input of the image.
grep -vxF "devices/$DEVICE/TESTING.md" "$work/files" >"$work/list" || true
LC_ALL=C sort -u -o "$work/list" "$work/list"

# The version line changes whenever the set of inputs (or their meaning) is
# changed on purpose, so that every build is made again once.
{
  printf 'myusen-build-inputs v1\n'
  printf 'pins %s\n' "$(jq -cS . "$PINS")"
  while IFS= read -r rel; do
    f="$ROOT/$rel"
    if [[ -L "$f" ]]; then
      printf 'link %s -> %s\n' "$rel" "$(readlink "$f")"
    elif [[ "$rel" == .github/* ]]; then
      printf '%s %s\n' "$(sed '/^[[:space:]]*#/d' "$f" | sha256sum | cut -d' ' -f1)" "$rel"
    else
      mode=-
      [[ ! -x "$f" ]] || mode=x
      printf '%s %s %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$mode" "$rel"
    fi
  done <"$work/list"
} | sha256sum | cut -d' ' -f1
