#!/usr/bin/env bash
# Check that SITE_URL serves the site whose sha256sums file has the hash SHA:
# the page, the list, and the index and a package of every feed. The CDN can
# serve the previous files for a while, so this retries for up to 10 minutes.
#
# Usage: verify.sh SITE_URL SHA
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 2 ]] || log::die "usage: verify.sh SITE_URL SHA"
site="${1%/}" want="$2"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fetch() { curl -fsSL --create-dirs -o "$work/$1" "$site/$1$query"; }
check() {
  fetch sha256sums && [[ "$(sha256sum "$work/sha256sums" | cut -d' ' -f1)" == "$want" ]] || return 1
  local f
  while read -r _ f; do fetch "$f" || return 1; done <"$work/sha256sums"
  (cd "$work" && sha256sum --quiet -c sha256sums)
}

for ((i = 0; i < ${VERIFY_TRIES:-20}; i++)); do
  ((i == 0)) || sleep "${VERIFY_WAIT:-30}"
  query=""
  [[ "$site" == file://* ]] || query="?v=$want-$i"
  if check; then
    log::info "$site serves the new site ($(wc -l <"$work/sha256sums") files checked)"
    exit 0
  fi
done
log::die "$site does not serve the new site"
