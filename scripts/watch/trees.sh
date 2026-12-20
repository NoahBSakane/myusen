#!/usr/bin/env bash
# Shallow-clone the branch tip of every tree that an open ledger patch entry
# is checked against, into DEST/<tree>. Prints watch.sh's --tree arguments.
# Usage: trees.sh DEST
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 1 ]] || log::die "usage: trees.sh DEST"
dest="$1"
root="$(myusen::root)"
mkdir -p "$dest"
mapfile -t builds < <(python3 - "$root/ledger/ledger.yaml" <<'PY'
import sys, yaml
for e in yaml.safe_load(open(sys.argv[1], encoding="utf-8")).get("entries", []):
    if e.get("status") == "open" and str(e.get("upstream_check", "")).startswith("patch: "):
        print(e["used_by"][0])
PY
)
declare -A seen=()
for b in "${builds[@]}"; do
  pins="$("$root/scripts/build/pins.sh" "$b" main)"
  name="$(jq -r .tree.name <<<"$pins")"
  [[ -n "${seen[$name]:-}" ]] && continue
  git clone -q --depth 1 --branch "$(jq -r .tree.ref <<<"$pins")" "$(jq -r .tree.repo <<<"$pins")" "$dest/$name"
  seen[$name]=1
  printf -- '--tree\n%s=%s\n' "$name" "$dest/$name"
done
