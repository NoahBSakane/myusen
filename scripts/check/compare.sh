#!/usr/bin/env bash
# Compare two sysupgrade images of the same device (DESIGN §5-8: our build
# against the upstream builder's): image, kernel and root file system sizes,
# kernel version, installed packages (only in one, different versions) and
# first-boot scripts. Prints a Markdown report.
#
# Usage: compare.sh OURS.bin THEIRS.bin
# Needs tar and unsquashfs (squashfs-tools). sysupgrade-tar images only.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 2 ]] || log::die "usage: compare.sh OURS.bin THEIRS.bin"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# unpack IMAGE NAME: the tar part (fwtool metadata trails it), then the root squashfs.
unpack() {
  local img="$1" d="$work/$2" root kernel
  mkdir -p "$d/tar"
  tar -xf "$img" -C "$d/tar" 2>/dev/null || true
  root="$(find "$d/tar" -type f -name root | head -n1)"
  kernel="$(find "$d/tar" -type f -name kernel | head -n1)"
  [[ -n "$root" ]] || log::die "$img: no root in the sysupgrade tar"
  # Only the parts the report reads: a full extraction fails as a normal user
  # on the device nodes in /dev.
  unsquashfs -q -no-xattrs -d "$d/rootfs" "$root" \
    lib/modules lib/apk/db usr/lib/opkg etc/uci-defaults >/dev/null
  stat -c %s "$img" >"$d/image.size"
  stat -c %s "$root" >"$d/root.size"
  if [[ -n "$kernel" ]]; then stat -c %s "$kernel"; else echo 0; fi >"$d/kernel.size"
  find "$d/rootfs/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort | head -n1 >"$d/kver"
  if [[ -f "$d/rootfs/lib/apk/db/installed" ]]; then
    awk '/^P:/ {p = substr($0, 3)} /^V:/ {print p "\t" substr($0, 3)}' "$d/rootfs/lib/apk/db/installed"
  elif [[ -d "$d/rootfs/usr/lib/opkg/info" ]]; then
    awk '/^Package:/ {p = $2} /^Version:/ {print p "\t" $2}' "$d/rootfs/usr/lib/opkg/status"
  else
    log::die "$img: no package database found"
  fi | sort -u >"$d/packages.tsv"
  find "$d/rootfs/etc/uci-defaults" -type f -printf '%f\n' 2>/dev/null | sort >"$d/uci-defaults"
}
unpack "$1" ours
unpack "$2" theirs

mib() { awk -v b="$1" 'BEGIN {printf "%.2f", b / 1048576}'; }
o="$work/ours" t="$work/theirs"
cut -f1 "$o/packages.tsv" | sort -u >"$work/o.names"
cut -f1 "$t/packages.tsv" | sort -u >"$work/t.names"
comm -23 "$work/o.names" "$work/t.names" >"$work/only-ours"
comm -13 "$work/o.names" "$work/t.names" >"$work/only-theirs"
join -t $'\t' "$o/packages.tsv" "$t/packages.tsv" | awk -F'\t' '$2 != $3' >"$work/versions"

list() { if [[ -s "$1" ]]; then tr '\n' ' ' <"$1" | sed 's/ $//'; else echo "なし"; fi; }

cat <<MD
## イメージの比較: 自前 と 上流ビルダー

| 項目 | 自前 | 上流 |
| --- | ---: | ---: |
| イメージ (MiB) | $(mib "$(cat "$o/image.size")") | $(mib "$(cat "$t/image.size")") |
| カーネル (MiB) | $(mib "$(cat "$o/kernel.size")") | $(mib "$(cat "$t/kernel.size")") |
| ルート squashfs (MiB) | $(mib "$(cat "$o/root.size")") | $(mib "$(cat "$t/root.size")") |
| カーネルの版 | $(cat "$o/kver") | $(cat "$t/kver") |
| パッケージ数 | $(wc -l <"$work/o.names") | $(wc -l <"$work/t.names") |
| うち kmod | $(grep -c '^kmod-' "$work/o.names" || true) | $(grep -c '^kmod-' "$work/t.names" || true) |

- 自前だけ ($(wc -l <"$work/only-ours")): $(list "$work/only-ours")
- 上流だけ ($(wc -l <"$work/only-theirs")): $(list "$work/only-theirs")
- 版が違う(上流→自前、$(wc -l <"$work/versions") 件): $(awk -F'\t' '{printf "%s%s %s→%s", (NR > 1 ? ", " : ""), $1, $3, $2}' "$work/versions" | cut -c1-3000)
- 初回起動スクリプト(uci-defaults)の違い: 自前だけ $(comm -23 "$o/uci-defaults" "$t/uci-defaults" | tr '\n' ' ')/ 上流だけ $(comm -13 "$o/uci-defaults" "$t/uci-defaults" | tr '\n' ' ')
MD
