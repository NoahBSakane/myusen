#!/usr/bin/env bash
# Gather the release assets of one build into DEST (DESIGN §9):
#   the sysupgrade image, the initramfs image(s), the manifest, the build's
#   buildinfo files, pins-used.json, build-inputs.json, image-report.json,
#   freshness.json, the kmod feed as one tar.zst, the license texts of the
#   Qualcomm binaries, and sha256sums over all of it. Also writes
#   DEST/../release-notes.md.
#
# Usage: collect.sh BUILD OPENWRT_DIR DEST
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 3 ]] || log::die "usage: collect.sh BUILD OPENWRT_DIR DEST"
BUILD="$1"
OPENWRT_DIR="$(cd -- "$2" && pwd)"
DEST="$3"
ROOT="$(myusen::root)"
DEVICE="$(build::device "$BUILD")"
DCONF="$ROOT/devices/$DEVICE/device.conf"
META="$OPENWRT_DIR/.myusen"
OUT="$OPENWRT_DIR/bin/targets/$(conf::require "$DCONF" TARGET)/$(conf::require "$DCONF" SUBTARGET)"
PROFILE="$(conf::require "$DCONF" PROFILE)"
CHANNEL="$(jq -r .channel "$META/pins-used.json")"
# The builder's commit: not GITHUB_SHA when another repository calls the workflow.
BUILDER_REPO="${BUILDER_REPO:-${GITHUB_REPOSITORY:-local}}"
BUILDER_SHA="${BUILDER_SHA:-${GITHUB_SHA:-$(git -C "$ROOT" rev-parse HEAD)}}"

mkdir -p "$DEST"
DEST="$(cd -- "$DEST" && pwd)"  # the freshness part below runs in OPENWRT_DIR
shopt -s nullglob
image_glob="$(conf::require "$DCONF" IMAGE_GLOB)"
# shellcheck disable=SC2206  # filename patterns from device.conf
images=("$OUT"/$image_glob)
initramfs=()
glob="$(conf::get "$DCONF" INITRAMFS_GLOB)"
# shellcheck disable=SC2206
[[ -z "$glob" ]] || initramfs=("$OUT"/$glob)
manifests=("$OUT"/*"$PROFILE"*.manifest)
((${#manifests[@]})) || manifests=("$OUT"/*.manifest)
((${#images[@]} == 1)) || log::die "no single image in $OUT"
cp "${images[0]}" "${manifests[0]}" "$DEST/"
((${#initramfs[@]})) && cp "${initramfs[@]}" "$DEST/"
((${#initramfs[@]})) || log::warn "no initramfs image in $OUT"
for f in config.buildinfo feeds.buildinfo version.buildinfo profiles.json; do
  [[ -f "$OUT/$f" ]] && cp "$OUT/$f" "$DEST/$f"
done
cp "$META/pins-used.json" "$DEST/"
[[ -f "$META/image-report.json" ]] && cp "$META/image-report.json" "$DEST/"

# kmod feed: the target packages (kernel and every kmod) and their signed
# index. Only this build's kernel can load them.
if [[ -d "$OUT/packages" ]]; then
  tar -C "$OUT" -cf - packages | zstd -q -19 -T0 -o "$DEST/kmod-feed.tar.zst"
else
  log::warn "no packages/ in $OUT: no kmod feed"
fi

# License texts of the binaries that may not be redistributed without them.
lic="$(mktemp -d)"
# Split the patterns without globbing them here: with nullglob on, a pattern
# that matches nothing in the current directory would vanish from the list.
read -ra license_patterns <<<"$(conf::get "$DCONF" BINARY_LICENSES)"
for pat in "${license_patterns[@]}"; do
  # shellcheck disable=SC2231  # $pat is a filename pattern from device.conf
  for f in "$OPENWRT_DIR"/build_dir/target-*/$pat; do
    [[ -f "$f" ]] || continue
    d="$lic/$(basename "$(dirname "$f")")"
    mkdir -p "$d" && cp "$f" "$d/"
  done
done
if [[ -n "$(conf::get "$DCONF" BINARY_LICENSES)" ]]; then
  if [[ -n "$(find "$lic" -type f -print -quit)" ]]; then
    tar -C "$lic" -cf - . | zstd -q -19 -o "$DEST/binary-licenses.tar.zst"
    log::info "binary licenses: $(cd "$lic" && find . -type f | sort | tr '\n' ' ')"
  else
    log::error "BINARY_LICENSES matched nothing; candidates:"
    find "$OPENWRT_DIR"/build_dir/target-*/ -maxdepth 2 -iname '*licen[cs]e*' \
      \( -path '*firmware*' -o -path '*ipq-wifi*' \) >&2 || true
    # A public release may not carry the binaries without their licenses.
    [[ "${REPO_PUBLIC:-false}" != true ]] || exit 1
  fi
fi
rm -rf "$lic"
shopt -u nullglob

# Freshness (DESIGN §1): how far the pinned tree is behind its branch tip,
# and the versions that matter.
cd "$OPENWRT_DIR"
repo="$(jq -r '.tree.repo' "$META/pins-used.json")"
ref="$(jq -r '.tree.ref' "$META/pins-used.json")"
sha="$(jq -r '.tree.sha' "$META/pins-used.json")"
tip="$(git ls-remote "$repo" "refs/heads/$ref" | cut -f1 || true)"
commit_time="$(git show -s --format=%cI "$sha")"
age_days=$(( ($(date -u +%s) - $(git show -s --format=%ct "$sha")) / 86400 ))
version() { awk -v p="$1" '$1 == p { print $NF; exit }' "${manifests[0]}"; }
jq -n --arg build "$BUILD" --arg built "$(date -u +%FT%TZ)" \
  --arg tree "$(jq -r '.tree.name' "$META/pins-used.json")" --arg repo "$repo" --arg ref "$ref" \
  --arg sha "$sha" --arg tip "$tip" --arg commit_time "$commit_time" --argjson age "$age_days" \
  --arg kernel "$(version kernel)" --arg base "$(version base-files)" \
  --arg nss_fw "$(awk '$1 ~ /^nss-firmware/ { print $1 " " $NF }' "${manifests[0]}" | paste -sd ';')" \
  --arg channel "$CHANNEL" --arg builder "$BUILDER_REPO" --arg builder_sha "$BUILDER_SHA" \
  '{build: $build, channel: $channel, built: $built,
    builder: {repo: $builder, sha: $builder_sha},
    tree: {name: $tree, repo: $repo, ref: $ref, sha: $sha, commit_time: $commit_time,
           branch_tip: $tip, at_tip: ($tip == $sha),
           age_days: $age},
    versions: {kernel: $kernel, "base-files": $base, "nss-firmware": $nss_fw}}' \
  >"$DEST/freshness.json"

# The fingerprint of the inputs: the daily build compares it with the newest
# main release to decide whether this build has changed.
digest="$("$ROOT/scripts/build/fingerprint.sh" "$BUILD" "$CHANNEL" "$META/pins-used.json")"
jq -n --arg build "$BUILD" --arg channel "$CHANNEL" --arg digest "$digest" \
  '{build: $build, channel: $channel, version: 1, digest: $digest}' >"$DEST/build-inputs.json"

(cd "$DEST" && rm -f sha256sums && find . -maxdepth 1 -type f -printf '%f\n' | sort | xargs sha256sum >"$OPENWRT_DIR/.myusen/sha256sums" && mv "$OPENWRT_DIR/.myusen/sha256sums" sha256sums)

# Release notes: the GPL source is the pinned SHAs (DESIGN §9).
{
  echo "## $BUILD($CHANNEL)"
  echo
  if [[ "$CHANNEL" == lab ]]; then
    echo "**試験中。** 先行の取り込みを試す版で、動かないことがある。本番の実機には入れない。"
    echo
  fi
  conf::get "$(build::dir "$BUILD")/build.conf" DESCRIPTION
  echo
  echo "- イメージ: \`$(basename "${images[0]}")\`($(jq -r '.size_mib // "?"' "$META/image-report.json" 2>/dev/null) MiB$(jq -r 'if .limit_mib then "、上限 \(.limit_mib) MiB" else "" end' "$META/image-report.json" 2>/dev/null))"
  echo "- カーネル: $(version kernel)"
  echo "- ソースツリーの古さ: $(jq -r '.tree.age_days' "$DEST/freshness.json") 日(先端と同じ: $(jq -r '.tree.at_tip' "$DEST/freshness.json"))"
  echo
  echo "### ソース(GPL)"
  echo
  jq -r '"- \(.tree.name): \(.tree.repo) `\(.tree.sha)`", (.feeds[] | "- feed \(.name): \(.repo) `\(.sha)`")' "$META/pins-used.json"
  echo "- ビルダー: ${GITHUB_SERVER_URL:-https://github.com}/$BUILDER_REPO \`$BUILDER_SHA\`"
  echo
  echo "無保証・自己責任。"
} >"$(dirname "$DEST")/release-notes.md"
log::info "collected $(find "$DEST" -maxdepth 1 -type f | wc -l) files into $DEST"
