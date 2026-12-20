#!/usr/bin/env bash
# Check that defconfig kept what the build asked for (DESIGN §7 "config の検証").
# Kconfig silently drops a symbol whose dependencies are unmet, so an image can
# lose a package without any error; this stops the build instead.
#   =y        must still be =y
#   =m        must be =m, or =y (allowed, reported: something selected it)
#   string    must be exactly the same
#   n         not asserted (another package may legitimately select it),
#             reported when it came back on
# It also checks that exactly one device is selected and multi-profile is off
# (DESIGN §5-2).
#
# Usage: config.sh REQUESTED_TSV DOT_CONFIG [REPORT]
#        (prepare.sh leaves REQUESTED_TSV in OPENWRT_DIR/.myusen/requested.tsv)
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -ge 2 ]] || log::die "usage: config.sh REQUESTED_TSV DOT_CONFIG [REPORT]"
REQ="$1" CFG="$2" REPORT="${3:-/dev/null}"
[[ -f "$REQ" ]] || log::die "$REQ not found"
[[ -f "$CFG" ]] || log::die "$CFG not found"

rc=0
awk -F'\t' -v report="$REPORT" '
  FNR == NR {
    if ($0 ~ /^# CONFIG_[^ ]+ is not set$/) { split($0, a, " "); have[a[2]] = "n" }
    else if ($0 ~ /^CONFIG_[^=]+=/) { i = index($0, "="); have[substr($0, 1, i - 1)] = substr($0, i + 1) }
    next
  }
  {
    sym = $1; want = $2; src = $3; got = (sym in have) ? have[sym] : "(unset)"
    if (want == "y" && got != "y") { printf "dropped: %s=y (%s) is now %s\n", sym, src, got; bad++ }
    else if (want == "m" && got == "y") { printf "notice: %s=m (%s) became =y (selected by another package)\n", sym, src }
    else if (want == "m" && got != "m") { printf "dropped: %s=m (%s) is now %s\n", sym, src, got; bad++ }
    else if (want == "n" && got != "n" && got != "(unset)") { printf "notice: %s=n (%s) is %s (selected by another package)\n", sym, src, got }
    else if (want != "y" && want != "m" && want != "n" && got != want) { printf "changed: %s=%s (%s) is now %s\n", sym, want, src, got; bad++ }
  }
  END { exit bad > 0 }' "$CFG" "$REQ" | tee "$REPORT" || rc=1

# Exactly one device: CONFIG_TARGET_<target>_<subtarget>_DEVICE_<profile>=y
# (single profile) or CONFIG_TARGET_DEVICE_<...>=y (multi profile).
devices="$(grep -cE '^CONFIG_TARGET_(DEVICE_)?[A-Za-z0-9]+_[A-Za-z0-9]+_DEVICE_[^=]+=y$' "$CFG" || true)"
if [[ "$devices" != 1 ]]; then
  echo "device: $devices devices selected, want exactly 1" | tee -a "$REPORT"
  rc=1
fi
if grep -qx 'CONFIG_TARGET_MULTI_PROFILE=y' "$CFG"; then
  echo "device: CONFIG_TARGET_MULTI_PROFILE is on" | tee -a "$REPORT"
  rc=1
fi

if ((rc)); then
  log::error "the configuration lost requested symbols or selects more than one device (see above)"
  exit 1
fi
log::info "config check passed ($(wc -l <"$REQ") requested symbols)"
