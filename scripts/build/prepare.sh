#!/usr/bin/env bash
# Prepare a checked-out OpenWrt tree for one build:
#   1. resolve the pins and compose the requested configuration
#   2. apply the tree patches of the device and the features
#   3. write feeds.conf from the pins, update and install the feeds
#   4. apply the feed patches
#   5. write .config and run defconfig
#   6. layer the overlay files of the device and the features into files/
#
# What the build was asked for is kept in OPENWRT_DIR/.myusen/ for the checks
# and the release: pins-used.json, requested.tsv, requested.config, patches.tsv.
#
# Usage: prepare.sh BUILD OPENWRT_DIR [CHANNEL]
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 2 ]] || log::die "usage: prepare.sh BUILD OPENWRT_DIR [CHANNEL]"
BUILD="$1"
OPENWRT_DIR="$(cd -- "$2" && pwd)"
CHANNEL="${3:-main}"
ROOT="$(myusen::root)"
DEVICE="$(build::device "$BUILD")"
META="$OPENWRT_DIR/.myusen"
mkdir -p "$META"

# The sources of patches and overlays, least to most specific: features in
# build.conf order, then the device.
SOURCES=()
while IFS= read -r f; do SOURCES+=("features/$f"); done < <(build::features "$BUILD")
SOURCES+=("devices/$DEVICE")

# 1. Pins and requested configuration.
log::info "Resolving pins for $BUILD ($CHANNEL)"
"$ROOT/scripts/build/pins.sh" "$BUILD" "$CHANNEL" >"$META/pins-used.json"
"$ROOT/scripts/build/compose.sh" "$BUILD" "$META/pins-used.json" >"$META/requested.tsv"
"$ROOT/scripts/build/compose.sh" --render "$META/requested.tsv" >"$META/requested.config"

cd "$OPENWRT_DIR"
want="$(jq -r '.tree.sha' "$META/pins-used.json")"
have="$(git rev-parse HEAD)"
[[ "$have" == "$want" ]] || log::die "the tree is at $have, but the pins want $want"

# apply_patch DIR PATCH LABEL: a patch that reverse-applies is already in the
# target (upstream merged it) and is skipped; patches.tsv records that so the
# ledger can close the entry.
: >"$META/patches.tsv"
apply_patch() {
  local dir="$1" p="$2" label="$3" rel="${2#"$ROOT"/}"
  if patch -p1 -d "$dir" --dry-run --forward -s <"$p" >/dev/null 2>&1; then
    log::info "Applying $rel to $label"
    patch -p1 -d "$dir" --forward -s <"$p"
    printf '%s\tapplied\n' "$rel" >>"$META/patches.tsv"
  elif patch -p1 -d "$dir" --dry-run --reverse -s <"$p" >/dev/null 2>&1; then
    log::warn "$rel is already in $label (merged upstream?); skipped"
    printf '%s\tmerged\n' "$rel" >>"$META/patches.tsv"
  else
    log::die "$rel does not apply to $label"
  fi
}

shopt -s nullglob
# 2. Tree patches, before the feeds so the target metadata sees them.
for src in "${SOURCES[@]}"; do
  for p in "$ROOT/$src/patches/tree"/*.patch; do apply_patch . "$p" "the tree"; done
done

# 3. Feeds, exactly as pinned.
log::info "Writing feeds.conf from the pins"
"$ROOT/scripts/build/pins.sh" --feeds-conf "$META/pins-used.json" | tee feeds.conf >&2
./scripts/feeds update -a
./scripts/feeds install -a

# 4. Feed patches (patches/feeds/<feed>/*.patch, paths relative to the feed).
for src in "${SOURCES[@]}"; do
  for p in "$ROOT/$src/patches/feeds"/*/*.patch; do
    feed="$(basename "$(dirname "$p")")"
    [[ -d "feeds/$feed" ]] || log::die "${p#"$ROOT"/} is for feed '$feed', which is not pinned"
    apply_patch "feeds/$feed" "$p" "feed $feed"
  done
done
shopt -u nullglob

# 5. .config.
log::info "Writing .config ($(wc -l <"$META/requested.tsv") requested symbols) and running defconfig"
cp "$META/requested.config" .config
make defconfig >/dev/null

# A pinned feed that is not one of the tree's default feeds is there for the
# packages the features ask for, not to have every package in it built.
default_feeds="$(awk '/^src-/ { print $2 }' feeds.conf.default)"
while IFS= read -r feed; do
  grep -qxF "$feed" <<<"$default_feeds" && continue
  sed -i "s/^CONFIG_FEED_${feed}=.*/# CONFIG_FEED_${feed} is not set/" .config
done < <(jq -r '.feeds[].name' "$META/pins-used.json")

# 6. Overlays. Two sources that ship the same path stop the build: which one
# wins would otherwise depend on the order of FEATURES.
log::info "Layering overlay files"
rm -rf files
mkdir -p files
declare -A owner=()
for src in "${SOURCES[@]}"; do
  [[ -d "$ROOT/$src/files" ]] || continue
  while IFS= read -r -d '' f; do
    rel="${f#"$ROOT/$src/files/"}"
    [[ -z "${owner[$rel]:-}" ]] || log::die "files/$rel is shipped by both ${owner[$rel]} and $src"
    owner[$rel]="$src"
  done < <(find "$ROOT/$src/files" \( -type f -o -type l \) -print0)
  log::info "  $src/files"
  cp -a "$ROOT/$src/files/." files/
done

log::info "Ready: $BUILD on $(jq -r '.tree.name + "@" + .tree.sha' "$META/pins-used.json")"
