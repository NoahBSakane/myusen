#!/usr/bin/env bash
# Check the built image (DESIGN §7 "イメージの中身の検査", §5-6):
#   - the sysupgrade image exists, exactly one
#   - its size is within the device's limit (IMAGE_LIMIT_MIB, when set)
#   - every package requested =y is in the image's manifest
#   - the size against the previous release's report (growth is reported)
# Writes image-report.json next to the requested config.
#
# Usage: image.sh BUILD OPENWRT_DIR [PREVIOUS_REPORT_JSON]
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 2 ]] || log::die "usage: image.sh BUILD OPENWRT_DIR [PREVIOUS_REPORT_JSON]"
BUILD="$1"
OPENWRT_DIR="$(cd -- "$2" && pwd)"
PREV="${3:-}"
ROOT="$(myusen::root)"
DEVICE="$(build::device "$BUILD")"
DCONF="$ROOT/devices/$DEVICE/device.conf"
META="$OPENWRT_DIR/.myusen"
OUT="$OPENWRT_DIR/bin/targets/$(conf::require "$DCONF" TARGET)/$(conf::require "$DCONF" SUBTARGET)"
PROFILE="$(conf::require "$DCONF" PROFILE)"
GLOB="$(conf::require "$DCONF" IMAGE_GLOB)"
LIMIT="$(conf::get "$DCONF" IMAGE_LIMIT_MIB)"

[[ -d "$OUT" ]] || log::die "$OUT not found: did the build run?"
shopt -s nullglob
# shellcheck disable=SC2206  # GLOB is a filename pattern from device.conf
images=("$OUT"/$GLOB)
manifests=("$OUT"/*"$PROFILE"*.manifest)
((${#manifests[@]})) || manifests=("$OUT"/*.manifest)
shopt -u nullglob

rc=0
((${#images[@]} == 1)) || log::die "want exactly one image matching $GLOB in $OUT, found ${#images[@]}"
((${#manifests[@]} == 1)) || log::die "want exactly one manifest in $OUT, found ${#manifests[@]}"
image="${images[0]}"
size="$(stat -c %s "$image")"
mib="$(awk -v s="$size" 'BEGIN { printf "%.2f", s / 1048576 }')"
log::info "image: $(basename "$image"), $mib MiB"

limit_ok=true
if [[ -n "$LIMIT" ]]; then
  if ((size > LIMIT * 1048576)); then
    log::error "the image is $mib MiB, over the limit of $LIMIT MiB (devices/$DEVICE/device.conf)"
    limit_ok=false; rc=1
  fi
else
  log::warn "devices/$DEVICE has no image limit yet; size recorded only"
fi

# Manifest lines are "name version" (apk) or "name - version" (opkg). A
# library with an ABI_VERSION is named with that version appended in the
# image (libopenssl -> libopenssl3, libustream-openssl ->
# libustream-openssl20201210; a name that ends in a digit gets a "-" first,
# include/feeds.mk FormatABISuffix), so that form also counts.
missing=()
while IFS= read -r pkg; do
  awk -v p="$pkg" '
    BEGIN { abi = (p ~ /[0-9]$/) ? "^-[0-9][0-9.]*$" : "^[0-9][0-9.]*$" }
    $1 == p { found = 1 }
    index($1, p) == 1 && substr($1, length(p) + 1) ~ abi { found = 1 }
    END { exit !found }' "${manifests[0]}" || missing+=("$pkg")
done < <(awk -F'\t' '$1 ~ /^CONFIG_PACKAGE_/ && $2 == "y" { sub(/^CONFIG_PACKAGE_/, "", $1); print $1 }' "$META/requested.tsv")
if ((${#missing[@]})); then
  log::error "requested =y but not in the image: ${missing[*]}"
  rc=1
fi

prev_size=null
if [[ -n "$PREV" && -s "$PREV" ]]; then
  prev_size="$(jq -r '.size // "null"' "$PREV")"
  if [[ "$prev_size" != null ]]; then
    delta=$((size - prev_size))
    log::info "size against the previous release: $(awk -v d="$delta" 'BEGIN { printf "%+.2f", d / 1048576 }') MiB"
    ((delta <= 1048576)) || log::warn "the image grew by more than 1 MiB since the previous release"
  fi
fi

jq -n --arg build "$BUILD" --arg image "$(basename "$image")" --argjson size "$size" \
  --arg limit "$LIMIT" --argjson limit_ok "$limit_ok" --argjson prev "$prev_size" \
  --arg manifest "$(basename "${manifests[0]}")" \
  --argjson missing "$(printf '%s\n' "${missing[@]}" | jq -R . | jq -s 'map(select(. != ""))')" \
  --argjson packages "$(grep -c . "${manifests[0]}")" \
  '{build: $build, image: $image, size: $size, size_mib: ($size / 1048576 * 100 | round / 100),
    limit_mib: (if $limit == "" then null else ($limit | tonumber) end), within_limit: $limit_ok,
    previous_size: $prev, manifest: $manifest, packages: $packages, missing: $missing}' \
  >"$META/image-report.json"
cat "$META/image-report.json"
exit "$rc"
