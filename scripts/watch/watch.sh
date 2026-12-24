#!/usr/bin/env bash
# Upstream watch (DESIGN §2): compare every pinned tree and feed, and the extra
# sources in scripts/watch/sources.json, with the tip of its branch; classify
# the changed paths S/B/R/N (S also by the commit messages); follow the
# ledger's upstream checks; and list new OpenWrt security advisories. Writes,
# into OUT:
#   state.json     the new state (pass it back with --state next time)
#   events.json    every event
#   public.md      the Issue body without S events and advisories
#   private.md     S events and advisories only (empty when there are none)
#   closable.txt   ledger ids whose upstream check says landed
#   result.json    {changed, digest, public, private, closable}
#
# Usage: watch.sh --out DIR [--state FILE] [--installed FILE] [--tree NAME=DIR]...
#   --installed  installed package names, one per line (scripts/watch/installed.sh)
#   --tree       a checkout of a tree's branch tip, for the ledger's patch checks
# Needs gh (REST only), jq, git and python3 with PyYAML.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

ROOT="$(myusen::root)"
WATCH="$ROOT/scripts/watch"
OUT="" STATE="" INSTALLED=""
declare -A TREES=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --state) STATE="$2"; shift 2 ;;
    --installed) INSTALLED="$2"; shift 2 ;;
    --tree) TREES["${2%%=*}"]="${2#*=}"; shift 2 ;;
    *) log::die "unknown argument: $1" ;;
  esac
done
[[ -n "$OUT" ]] || log::die "usage: watch.sh --out DIR [--state FILE] [--installed FILE] [--tree NAME=DIR]..."
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

prior='{}'
[[ -n "$STATE" && -s "$STATE" ]] && prior="$(cat "$STATE")"

# --- inputs ---------------------------------------------------------------

# Installed names: given, or none (B is then never reached).
if [[ -n "$INSTALLED" ]]; then
  grep -v '^[[:space:]]*\(#\|$\)' "$INSTALLED" | sort -u | jq -R . | jq -s . >"$WORK/installed.json"
else
  echo '[]' >"$WORK/installed.json"
fi

# Rules plus our own targets from devices/.
own=()
for conf in "$ROOT"/devices/*/device.conf; do
  [[ -f "$conf" ]] && own+=("$(conf::get "$conf" TARGET)")
done
jq '. + {own_targets: ($ARGS.positional | unique)}' "$WATCH/rules.json" --args "${own[@]}" >"$WORK/rules.json"

# Ledger as JSON (tier per repo, upstream checks).
python3 - "$ROOT/ledger/ledger.yaml" >"$WORK/ledger.json" <<'PY'
import json, sys, yaml
data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
print(json.dumps(data.get("entries", []), default=str))
PY

repo_slug() { sed -E 's#^https://github\.com/##; s#\.git$##' <<<"$1"; }

# Sources: one per repo@ref, from every build's pins, then sources.json.
: >"$WORK/sources.jsonl"
mapfile -t builds < <(find "$ROOT/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | sort)
for b in "${builds[@]}"; do
  [[ -f "$ROOT/builds/$b/pins-main.json" ]] || continue
  "$ROOT/scripts/build/pins.sh" "$b" main | jq -c --arg build "$b" '
    ([.tree + {role: "tree"}] + [.feeds[] + {role: "feed"}])[]
    | {build: $build, role, name, repo, ref, sha}' >>"$WORK/sources.jsonl"
done
jq -c --slurpfile ledger "$WORK/ledger.json" -s '
  def slug: sub("^https://github\\.com/"; "") | sub("\\.git$"; "");
  def layout: if .role == "tree" then "tree"
    elif .name == "luci" then "luci"
    elif .name == "nss" then "nss"
    elif (.name | IN("packages", "routing", "telephony", "video")) then "packages"
    else "other" end;
  group_by((.repo | slug) + "@" + .ref)
  | map(. as $g | ($g[0].repo | slug) as $slug
      | {key: ($slug + "@" + $g[0].ref), kind: "compare", repo: $slug, ref: $g[0].ref,
         name: $g[0].name, layout: ($g[0] | layout),
         shas: ([$g[].sha] | unique), builds: ([$g[].build] | unique),
         tier: (first($ledger[0][] | select((.source.repo // "" | slug) == $slug) | .tier) // 3)})
  | .[]' "$WORK/sources.jsonl" >"$WORK/watched.jsonl"
jq -c '.sources[] | . + {key: (.repo + "@" + (.ref // "tags")), shas: (if .baseline then [.baseline] else [] end), layout: (.layout // "other")}' \
  "$WATCH/sources.json" >>"$WORK/watched.jsonl"

# --- helpers --------------------------------------------------------------

api() { gh api "$@"; }

# Changed paths between two commits. compare lists at most 300 files; past
# that, diff the two complete trees.
changed_paths() {
  local repo="$1" base="$2" head="$3" cmp="$4" n
  n="$(jq '.files // [] | length' "$cmp")"
  if (( n < 300 )); then
    jq -r '.files // [] | .[].filename' "$cmp"
    return
  fi
  local t1 t2
  t1="$(api "repos/$repo/git/commits/$base" --jq .tree.sha)"
  t2="$(api "repos/$repo/git/commits/$head" --jq .tree.sha)"
  api "repos/$repo/git/trees/$t1?recursive=1" >"$WORK/t1.json"
  api "repos/$repo/git/trees/$t2?recursive=1" >"$WORK/t2.json"
  if jq -e '.truncated' "$WORK/t1.json" "$WORK/t2.json" >/dev/null; then
    log::die "$repo: recursive tree truncated; cannot list changed paths"
  fi
  jq -rn --slurpfile a "$WORK/t1.json" --slurpfile b "$WORK/t2.json" '
    def m($t): [$t.tree[] | select(.type != "tree") | {key: .path, value: [.sha, .mode]}] | from_entries;
    (m($a[0])) as $x | (m($b[0])) as $y
    | ([$x, $y] | map(keys) | add | unique)[] | select($x[.] != $y[.])'
}

: >"$WORK/events.jsonl"
event() { jq -c . >>"$WORK/events.jsonl"; }
: >"$WORK/snapshot.jsonl"
snap() { jq -c . >>"$WORK/snapshot.jsonl"; }

# --- compare sources ------------------------------------------------------

while IFS= read -r src; do
  kind="$(jq -r .kind <<<"$src")"
  repo="$(jq -r .repo <<<"$src")"
  key="$(jq -r .key <<<"$src")"
  if [[ "$kind" == "tags" ]]; then
    pattern="$(jq -r .pattern <<<"$src")"
    newest="$(git ls-remote --tags --refs "https://github.com/$repo.git" 'v*' \
      | sed 's#.*refs/tags/##' | grep -E "$pattern" | sort -V | tail -n1 || true)"
    [[ -n "$newest" ]] || log::die "$repo: no tag matches $pattern"
    old="$(jq -r --arg k "$key" '.snapshot.sources[$k].tag // empty' <<<"$prior")"
    jq -n --arg k "$key" --arg t "$newest" '{key: $k, tag: $t}' | snap
    if [[ -n "$old" && "$old" != "$newest" ]]; then
      jq -n --argjson s "$src" --arg old "$old" --arg new "$newest" \
        '{kind: "tag", source: $s.name, repo: $s.repo, tier: $s.tier, class: "要オーナー確認", detail: "\($old) → \($new)"}' | event
    fi
    continue
  fi
  ref="$(jq -r .ref <<<"$src")"
  meta="$(api "repos/$repo")"
  full="$(jq -r .full_name <<<"$meta")"
  archived="$(jq -r .archived <<<"$meta")"
  head="$(api "repos/$full/commits/$ref" --jq .sha)"
  jq -n --arg k "$key" --arg h "$head" --arg f "$full" --argjson a "$archived" \
    '{key: $k, head: $h, full_name: $f, archived: $a}' | snap
  if [[ "$full" != "$repo" ]]; then
    jq -n --argjson s "$src" --arg to "$full" '{kind: "renamed", source: $s.name, repo: $s.repo, tier: $s.tier, class: "R", detail: "→ \($to)"}' | event
  fi
  if [[ "$archived" == true ]]; then
    jq -n --argjson s "$src" '{kind: "archived", source: $s.name, repo: $s.repo, tier: $s.tier, class: "R", detail: "archived"}' | event
  fi
  mapfile -t shas < <(jq -r '.shas[]' <<<"$src")
  for sha in "${shas[@]}"; do
    [[ "$sha" == "$head" ]] && continue
    api "repos/$full/compare/$sha...$head" >"$WORK/cmp.json"
    status="$(jq -r .status "$WORK/cmp.json")"
    ahead="$(jq -r '.ahead_by // 0' "$WORK/cmp.json")"
    changed_paths "$full" "$sha" "$head" "$WORK/cmp.json" >"$WORK/paths.txt"
    "$WATCH/security-paths.sh" "$full" "$sha" "$head" "$(jq -r .layout <<<"$src")" \
      "$WORK/cmp.json" "$WORK/installed.json" "$WORK/rules.json" >"$WORK/secure.txt"
    jq -R . "$WORK/secure.txt" | jq -s . >"$WORK/secure.json"
    # A path that a later commit renamed or removed is not in the net diff.
    sort -u "$WORK/paths.txt" "$WORK/secure.txt" | jq -R . | jq -s -L "$WATCH" -c \
      --argjson s "$src" --arg sha "$sha" --arg head "$head" --arg status "$status" --argjson ahead "$ahead" \
      --slurpfile inst "$WORK/installed.json" --slurpfile rules "$WORK/rules.json" \
      --slurpfile secure "$WORK/secure.json" '
      include "classify";
      . as $paths
      | [$paths[] | [classify($s.layout; .; $secure[0]; $inst[0]; $rules[0]), .]] as $graded
      | {kind: "files", source: $s.name, repo: $s.repo, ref: $s.ref, tier: $s.tier,
         builds: ($s.builds // []), pin: $sha, head: $head, status: $status, ahead_by: $ahead,
         class: ([$graded[][0]] | max_grade), paths: $graded,
         installed_matches: installed_matches($s.layout; $paths; $inst[0])}' | event
    if [[ "$status" == diverged ]]; then
      jq -n --argjson s "$src" --arg sha "$sha" '{kind: "diverged", source: $s.name, repo: $s.repo, tier: $s.tier, class: "R", detail: "pin \($sha[0:12]) is not an ancestor of the tip (rebased?)"}' | event
    fi
  done
done <"$WORK/watched.jsonl"

# --- ledger ---------------------------------------------------------------

: >"$WORK/closable.txt"
: >"$WORK/patches.tsv"
while IFS= read -r e; do
  id="$(jq -r .id <<<"$e")"
  check="$(jq -r .upstream_check <<<"$e")"
  case "$check" in
    "pr: https://github.com/"*)
      url="${check#pr: }"
      path="${url#https://github.com/}"
      prepo="${path%/pull/*}"
      num="${path##*/pull/}"
      pr="$(api "repos/$prepo/pulls/$num" --jq '{state, merged}')"
      jq -n --arg k "pr:$id" --argjson p "$pr" '{key: $k, pr: $p}' | snap
      if jq -e .merged <<<"$pr" >/dev/null; then
        echo "$id" >>"$WORK/closable.txt"
        jq -n --arg id "$id" --arg url "$url" '{kind: "ledger_landed", source: $id, repo: "ledger", tier: "-", class: "R", detail: "\($url) merged; close the entry"}' | event
      elif [[ "$(jq -r .state <<<"$pr")" == closed ]]; then
        jq -n --arg id "$id" --arg url "$url" '{kind: "ledger_pr_closed", source: $id, repo: "ledger", tier: "-", class: "R", detail: "\($url) closed without merging"}' | event
      fi
      ;;
    "patch: "*)
      patch="${check#patch: }"
      tree="$(jq -r '.used_by[0]' <<<"$e")"
      tname="$("$ROOT/scripts/build/pins.sh" "$tree" main | jq -r .tree.name)"
      dir="${TREES[$tname]:-}"
      if [[ -z "$dir" ]]; then
        log::warn "ledger $id: no checkout of tree $tname given; patch check skipped"
        continue
      fi
      if git -C "$dir" apply --check "$ROOT/$patch" 2>/dev/null; then
        printf '%s\tapplies\n' "$patch" >>"$WORK/patches.tsv"
      elif git -C "$dir" apply -R --check "$ROOT/$patch" 2>/dev/null; then
        printf '%s\tmerged\n' "$patch" >>"$WORK/patches.tsv"
        echo "$id" >>"$WORK/closable.txt"
        jq -n --arg id "$id" '{kind: "ledger_landed", source: $id, repo: "ledger", tier: "-", class: "R", detail: "the patch reverse-applies on the tree tip; close the entry"}' | event
      else
        printf '%s\tstale\n' "$patch" >>"$WORK/patches.tsv"
        jq -n --arg id "$id" --arg p "$patch" '{kind: "ledger_patch_stale", source: $id, repo: "ledger", tier: "-", class: "R", detail: "\($p) no longer applies on the tree tip"}' | event
      fi
      jq -n --arg k "patch:$id" --arg r "$(tail -n1 "$WORK/patches.tsv" | cut -f2)" '{key: $k, patch: $r}' | snap
      ;;
  esac
done < <(jq -c '.[] | select(.status == "open")' "$WORK/ledger.json")

# --- OpenWrt security advisories ------------------------------------------

page=1
: >"$WORK/ghsa.jsonl"
while :; do
  api "repos/openwrt/openwrt/security-advisories?per_page=100&page=$page" >"$WORK/ghsa-page.json"
  jq -c '.[]' "$WORK/ghsa-page.json" >>"$WORK/ghsa.jsonl"
  (( $(jq length "$WORK/ghsa-page.json") < 100 )) && break
  page=$((page + 1))
  (( page <= 20 )) || log::die "security advisories: pagination limit reached"
done
jq -s -c '{key: "ghsa", ghsa: (map({key: .ghsa_id, value: (.updated_at // .published_at)}) | from_entries)}' \
  "$WORK/ghsa.jsonl" | snap
# The first run only records what exists; later runs report new or updated ones.
if jq -e '.snapshot.ghsa' <<<"$prior" >/dev/null; then
  jq -c -L "$WATCH" --argjson prior "$prior" \
    --slurpfile inst "$WORK/installed.json" --slurpfile rules "$WORK/rules.json" '
    include "classify";
    select(($prior.snapshot.ghsa[.ghsa_id] // "") != (.updated_at // .published_at))
    | advisory_matches(.; $inst[0]; $rules[0]) as $m
    | {kind: "ghsa", source: .ghsa_id, repo: "openwrt/openwrt", tier: 3,
       class: (if ($m.matched | length) > 0 then "要オーナー確認" else "S" end),
       detail: (.summary // ""), url: .html_url,
       target_packages: $m.targets, installed_matches: $m.matched,
       new: (($prior.snapshot.ghsa[.ghsa_id] // null) == null)}' "$WORK/ghsa.jsonl" >>"$WORK/events.jsonl"
fi

# --- outputs --------------------------------------------------------------

jq -s -c 'map({key: .key, value: del(.key)}) | from_entries | {sources: (with_entries(select(.key | test("^(pr|patch):|^ghsa$") | not))), ledger: (with_entries(select(.key | test("^(pr|patch):")))), ghsa: (.ghsa.ghsa // {})}' \
  "$WORK/snapshot.jsonl" >"$WORK/snapshot.json"
digest="$(jq -cS . "$WORK/snapshot.json" | sha256sum | cut -d' ' -f1)"
jq -s . "$WORK/events.jsonl" >"$OUT/events.json"
sort -u "$WORK/closable.txt" >"$OUT/closable.txt"
cp "$WORK/patches.tsv" "$OUT/patches.tsv"

"$WATCH/report.sh" "$OUT/events.json" public >"$OUT/public.md"
"$WATCH/report.sh" "$OUT/events.json" private >"$OUT/private.md"

changed=false
[[ "$digest" != "$(jq -r '.digest // empty' <<<"$prior")" ]] && changed=true
jq -n --argjson snap "$(cat "$WORK/snapshot.json")" --arg d "$digest" --argjson prior "$prior" '
  {schema: 1, checked_at: (now | todate), digest: $d, snapshot: $snap,
   public_issue: ($prior.public_issue // null), private_issue: ($prior.private_issue // null)}' >"$OUT/state.json"
jq -n --argjson changed "$changed" --arg d "$digest" \
  --argjson pub "$(jq '[.[] | select(.kind != "ghsa" and (.class != "S" or (.paths // [] | any(.[0] != "S"))))] | length' "$OUT/events.json")" \
  --argjson priv "$(jq '[.[] | select(.kind == "ghsa" or .class == "S" or (.paths // [] | any(.[0] == "S")))] | length' "$OUT/events.json")" \
  --argjson clos "$(jq -R . "$OUT/closable.txt" | jq -s .)" \
  '{changed: $changed, digest: $d, public: $pub, private: $priv, closable: $clos}' | tee "$OUT/result.json"
