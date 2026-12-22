#!/usr/bin/env bash
# QEMU boot test of the common overlay (DESIGN §7 "QEMU での起動試験(共通
# overlay のみ)"): build an armsr/armv8 image with the upstream ImageBuilder,
# features/base-defaults (its files and packages) and the test files under
# scripts/check/qemu-files/, boot it in qemu-system-aarch64, and read the
# check lines the image prints on its console before powering off.
# A failure is a report only: nothing here gates a device build.
#
# Usage: qemu.sh IMAGEBUILDER_DIR OUT_DIR
#   Writes OUT_DIR/console.log and OUT_DIR/report.md; exits 1 when the image
#   did not boot to the end of the checks or a check failed.
#   QEMU_TIMEOUT (seconds, default 900) bounds the boot.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 2 ]] || log::die "usage: qemu.sh IMAGEBUILDER_DIR OUT_DIR"
IB="$(cd -- "$1" && pwd)"
mkdir -p "$2"
OUT="$(cd -- "$2" && pwd)"
ROOT="$(myusen::root)"
FEATURE="$ROOT/features/base-defaults"
TIMEOUT="${QEMU_TIMEOUT:-900}"

files="$OUT/files"
rm -rf "$files" "${OUT:?}/bin"
mkdir -p "$files"
cp -a "$FEATURE/files/." "$files/"
cp -a "$ROOT/scripts/check/qemu-files/." "$files/"

# packages.txt: one name per line, "name=m" means a package feed only (not in
# the image), "#" starts a comment.
mapfile -t packages < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$FEATURE/packages.txt" | grep -v -e '^$' -e '=m$' | sed 's/=y$//')
log::info "packages: ${packages[*]:-(none)}"

make -C "$IB" -s image PROFILE=generic PACKAGES="${packages[*]}" FILES="$files" BIN_DIR="$OUT/bin" >"$OUT/imagebuilder.log" 2>&1 \
  || { tail -n 40 "$OUT/imagebuilder.log" >&2; log::die "the ImageBuilder failed"; }

shopt -s nullglob
kernels=("$OUT"/bin/*-generic-kernel.bin)
rootfss=("$OUT"/bin/*-generic-ext4-rootfs.img.gz)
shopt -u nullglob
((${#kernels[@]} == 1 && ${#rootfss[@]} == 1)) || { ls -l "$OUT/bin" >&2; log::die "want one kernel and one ext4 rootfs in $OUT/bin"; }
gzip -dc "${rootfss[0]}" >"$OUT/rootfs.img" || true  # gzip warns about trailing padding
[[ -s "$OUT/rootfs.img" ]] || log::die "could not unpack ${rootfss[0]}"

accel=(-accel tcg)
[[ -w /dev/kvm && "$(uname -m)" == aarch64 ]] && accel=(-accel kvm)
log::info "booting (timeout ${TIMEOUT}s)"
rc=0
timeout "$TIMEOUT" qemu-system-aarch64 -M virt -cpu cortex-a57 -smp 2 -m 512 "${accel[@]}" \
  -display none -monitor none -serial "file:$OUT/console.log" -no-reboot \
  -kernel "${kernels[0]}" -append "root=/dev/vda rootwait console=ttyAMA0" \
  -drive "file=$OUT/rootfs.img,format=raw,if=virtio" \
  -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= </dev/null 2>"$OUT/qemu.log" || rc=$?
((rc == 124)) && log::warn "QEMU did not power off within ${TIMEOUT}s"
((rc == 0 || rc == 124)) || log::warn "QEMU exited with $rc: $(tail -n 3 "$OUT/qemu.log" | tr '\n' ' ')"

tr -d '\r' <"$OUT/console.log" | grep -o 'MYUSEN-QEMU: .*' >"$OUT/results.txt" || true
version="$(sed -n 's/^MYUSEN-QEMU: start //p' "$OUT/results.txt" | head -n1)"
ok="$(grep -c '^MYUSEN-QEMU: ok ' "$OUT/results.txt" || true)"
mapfile -t ng < <(sed -n 's/^MYUSEN-QEMU: ng //p' "$OUT/results.txt")
done_seen=false
grep -qx 'MYUSEN-QEMU: done' "$OUT/results.txt" && done_seen=true

{
  echo "## QEMU 起動試験(共通 overlay)"
  echo
  echo "- 元: ${version:-起動の途中で止まった}(armsr/armv8)"
  echo "- 合格 ${ok} 件、不合格 ${#ng[@]} 件"
  # shellcheck disable=SC2016  # the backticks are Markdown
  ((${#ng[@]} == 0)) || printf -- '- 不合格: `%s`\n' "${ng[@]}"
  grep '^MYUSEN-QEMU: skip ' "$OUT/results.txt" | sed 's/^MYUSEN-QEMU: skip /- 対象外: /' || true
  if ! $done_seen; then
    if [[ -s "$OUT/qemu.log" ]]; then
      echo "- QEMU のエラー出力:"
      echo
      echo '```'
      tail -n 10 "$OUT/qemu.log"
      echo '```'
    fi
    echo "- 確認の最後まで届かなかった。コンソールの最後:"
    echo
    echo '```'
    tail -n 30 "$OUT/console.log" | tr -d '\r'
    echo '```'
  fi
} >"$OUT/report.md"
cat "$OUT/report.md"

$done_seen && ((${#ng[@]} == 0))
