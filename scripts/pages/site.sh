#!/usr/bin/env bash
# Assemble the Pages site from the list releases.sh made:
#   index.html, index.json    the builds per device and channel
#   feeds/<tag>/              the kmod feed of a release (packages.adb, *.apk)
#   sha256sums                what the deployment is checked against
#
# Usage: site.sh INDEX_JSON OUT_DIR SITE_URL
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 3 ]] || log::die "usage: site.sh INDEX_JSON OUT_DIR SITE_URL"
index="$1" out="$2" site="${3%/}"
here="$(myusen::root)/scripts/pages"
[[ ! -e "$out" ]] || log::die "$out exists already"
mkdir -p "$out/feeds"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cp "$index" "$out/index.json"
jq -r --arg site "$site" --arg now "$(date -u +%FT%TZ)" --rawfile css "$here/style.css" -f "$here/page.jq" "$index" >"$out/index.html"

while IFS=$'\t' read -r tag url sha; do
  log::info "feed $tag"
  curl -fsSL --retry 5 --retry-all-errors -o "$work/feed.tar.zst" "$url"
  [[ "$(sha256sum "$work/feed.tar.zst" | cut -d' ' -f1)" == "$sha" ]] || log::die "$url does not have the hash $sha"
  rm -rf "$work/feed"
  mkdir "$work/feed"
  zstd -qdc "$work/feed.tar.zst" | tar -C "$work/feed" --no-same-owner -xf -
  [[ -s "$work/feed/packages/packages.adb" ]] || log::die "$tag: no packages.adb in its feed"
  mv "$work/feed/packages" "$out/feeds/$tag"
done < <(jq -r '.builds[].channels[][] | select(.feed.on_pages) | [.tag, .feed.url, .feed.sha256] | @tsv' "$index")
chmod -R u=rwX,go=rX "$out"

# The index of every feed, and one package whose name has a "~" in it.
(cd "$out" && shopt -s nullglob && sha256sum index.html index.json feeds/*/packages.adb feeds/*/kernel-*.apk) >"$work/sums"
mv "$work/sums" "$out/sha256sums"

size="$(du -sm "$out" | cut -f1)"
((size < 1000)) || log::die "the site is $size MiB; Pages takes 1 GB"
log::info "site: $size MiB, $(find "$out/feeds" -mindepth 1 -maxdepth 1 | wc -l) feeds"
