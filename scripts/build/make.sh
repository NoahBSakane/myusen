#!/usr/bin/env bash
# Run the OpenWrt build in the current directory (the prepared tree) within
# the time the Actions job has left, so that ccache is still saved when the
# build does not finish: re-running the job then picks up from a warm cache.
#   JOB_START        epoch seconds when the job started (set by the workflow)
#   JOB_LIMIT_MIN    the job's timeout-minutes (default 360)
#   RESERVE_MIN      minutes kept for saving the cache, checks and upload (30)
# A module that fails to build is left out of the kmod feed (IGNORE_ERRORS=m):
# it is not in the image. Anything else that fails is built again with -j1
# V=s, and the end of the failing package's log is reported as an annotation.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

start="${JOB_START:-$(date +%s)}"
limit=$(( ${JOB_LIMIT_MIN:-360} * 60 ))
reserve=$(( ${RESERVE_MIN:-30} * 60 ))

budget() { echo $(( limit - reserve - ($(date +%s) - start) )); }

run() {
  local left
  left="$(budget)"
  ((left > 60)) || { log::error "no time left for the build"; return 124; }
  log::info "make $* (time left: $((left / 60)) min)"
  local rc=0
  timeout -s INT -k 120 "$left" make "$@" || rc=$?
  # timeout(1) answers 124 when make stopped on the INT, and 128+9 when make
  # did not stop within the grace time and was killed. A 137 with time still
  # left is something else killing make (the kernel's OOM killer).
  if ((rc == 137)) && (($(budget) <= 60)); then rc=124; fi
  return "$rc"
}

report_failure() {
  # The first failing package's log, from BUILD_LOG=1 (logs/), as one
  # annotation the API can read back.
  local f
  f="$(grep -rlE 'Error [0-9]+|error:' logs 2>/dev/null | head -n1 || true)"
  if [[ -n "$f" ]]; then
    log::error "build failed in ${f#logs/}:%0A$(tail -n 60 "$f" | sed 's/%/%25/g' | sed ':a;N;$!ba;s/\n/%0A/g')"
  fi
}

jobs=$(( $(nproc) + 1 ))
rc=0
run -j"$jobs" BUILD_LOG=1 IGNORE_ERRORS=m || rc=$?
if ((rc == 124)); then
  log::error "the time budget ran out before the build finished; ccache is saved, re-run the job to continue"
  exit 1
elif ((rc != 0)); then
  log::warn "parallel build failed (rc=$rc); building again with -j1 V=s"
  rc=0
  run -j1 V=s BUILD_LOG=1 IGNORE_ERRORS=m || rc=$?
  if ((rc == 124)); then
    report_failure
    log::error "the time budget ran out in the -j1 rebuild; see the build logs"
    exit 1
  elif ((rc != 0)); then
    report_failure
    exit "$rc"
  fi
fi
if [[ -x staging_dir/host/bin/ccache ]]; then staging_dir/host/bin/ccache -s || true; fi
log::info "build finished in $(( ($(date +%s) - start) / 60 )) min since the job started"
