#!/usr/bin/env bash
# Installed package names for the watch: for each build, the manifest of its
# newest pre-release in REPO; for a build without one, the =y packages that
# compose.sh requests. Plus installed-extra.txt. One name per line.
#
# Usage: installed.sh REPO     (owner/name; uses gh api)
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 1 ]] || log::die "usage: installed.sh REPO"
repo="$1"
root="$(myusen::root)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gh api "repos/$repo/releases?per_page=100" >"$work/releases.json"
{
  grep -v '^[[:space:]]*\(#\|$\)' "$root/scripts/watch/installed-extra.txt"
  while IFS= read -r b; do
    asset="$(jq -r --arg p "$b-main-" '
      [.[] | select(.tag_name | startswith($p))] | sort_by(.created_at) | last
      | (.assets // [])[] | select(.name | endswith(".manifest")) | .id' "$work/releases.json" | head -n1)"
    if [[ -n "$asset" ]]; then
      # A manifest line reads "name - version".
      gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$asset" | awk '{print $1}'
    else
      log::warn "$b: no release manifest yet; using the requested package list"
      "$root/scripts/build/compose.sh" "$b" | awk -F'\t' '$1 ~ /^CONFIG_PACKAGE_/ && $2 == "y" {sub(/^CONFIG_PACKAGE_/, "", $1); print $1}'
    fi
  done < <(find "$root/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | sort)
} | sort -u
