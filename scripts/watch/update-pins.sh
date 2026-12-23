#!/usr/bin/env bash
# Open a pull request that moves the main pins of every build to the tip of
# the tree and feeds they track (DESIGN §2, §3). A feed defined in a shared
# file (builds/_shared/*.json) is updated in that file, unless a build replaces
# the same feed name in its own pins file; a build's own tree and feeds are
# updated in builds/<name>/pins-main.json. Every update goes into one pull
# request from the branch watch/pins, based on the tip of main. While a pull
# request from that branch is open, nothing is created; a branch left without
# an open pull request is replaced.
#
# Prints the GitHub Actions output line pr=<number> when a pull request is
# opened (pr= otherwise).
#
# Usage: update-pins.sh    needs GH_TOKEN, GITHUB_REPOSITORY, COMMIT_NAME,
#                          COMMIT_EMAIL and an origin pointing at the repository
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

ROOT="$(myusen::root)"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY required}"
commit_name="${COMMIT_NAME:?COMMIT_NAME required}"
commit_email="${COMMIT_EMAIL:?COMMIT_EMAIL required}"
branch="watch/pins"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Do not stack another pull request on an open one from the update branch.
gh api --paginate --slurp "repos/$repo/pulls?state=open&per_page=100" >"$work/pr-pages.json"
jq 'add // []' "$work/pr-pages.json" >"$work/pulls.json"
existing="$(jq -r --arg repo "$repo" --arg branch "$branch" '
  [.[] | select(.head.ref == $branch and (.head.repo.full_name // "") == $repo) | .number]
  | first // empty' "$work/pulls.json")"
if [[ -n "$existing" ]]; then
  log::info "#$existing is already open from $branch; not opening another"
  echo "pr="
  exit 0
fi

# Candidates: each build's tree and own feeds, plus the shared feeds that the
# build actually uses (a feed of the same name in the build's own file wins).
candidates="$work/candidates.jsonl"
: >"$candidates"
while IFS= read -r b; do
  file="$ROOT/builds/$b/pins-main.json"
  [[ -f "$file" ]] || continue
  rel="builds/$b/pins-main.json"
  jq -c --arg file "$rel" '
    {file: $file, kind: "tree", name: .tree.name, repo: .tree.repo, ref: .tree.ref, sha: .tree.sha}' \
    "$file" >>"$candidates"
  jq -c --arg file "$rel" '.feeds[]? | {file: $file, kind: "feed", name, repo, ref, sha}' \
    "$file" >>"$candidates"
  mapfile -t shared < <(jq -r '.shared // [] | .[]' "$file")
  for s in "${shared[@]}"; do
    sfile="$ROOT/builds/$s"
    [[ -f "$sfile" ]] || log::die "$rel: shared file builds/$s not found"
    own="$(jq -c '[.feeds[]?.name]' "$file")"
    jq -c --arg file "builds/$s" --argjson own "$own" '
      .feeds[]? | select((.name as $n | $own | index($n)) == null)
      | {file: $file, kind: "feed", name, repo, ref, sha}' "$sfile" >>"$candidates"
  done
done < <(find "$ROOT/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | LC_ALL=C sort)
jq -s 'unique_by([.file, .kind, .name])' "$candidates" >"$work/unique.json"

declare -A tip_cache=()
tip_of() {
  local url="$1" ref="$2" key="$1@$2" slug tip
  if [[ -z "${tip_cache[$key]:-}" ]]; then
    slug="${url#https://github.com/}"
    slug="${slug%.git}"
    [[ "$slug" == */* ]] || log::die "not a GitHub repository: $url"
    tip="$(gh api "repos/$slug/commits/$ref" --jq .sha)"
    [[ "$tip" =~ ^[0-9a-f]{40}$ ]] || log::die "$slug@$ref: unexpected commit id: $tip"
    tip_cache[$key]="$tip"
  fi
  printf '%s\n' "${tip_cache[$key]}"
}

updates="$work/updates.jsonl"
: >"$updates"
while IFS= read -r c; do
  file="$(jq -r .file <<<"$c")"
  kind="$(jq -r .kind <<<"$c")"
  name="$(jq -r .name <<<"$c")"
  url="$(jq -r .repo <<<"$c")"
  ref="$(jq -r .ref <<<"$c")"
  old="$(jq -r .sha <<<"$c")"
  tip="$(tip_of "$url" "$ref")"
  if [[ "$tip" != "$old" ]]; then
    jq -cn --arg file "$file" --arg kind "$kind" --arg name "$name" --arg repo "$url" \
      --arg ref "$ref" --arg old "$old" --arg new "$tip" \
      '{file: $file, kind: $kind, name: $name, repo: $repo, ref: $ref, old: $old, new: $new}' >>"$updates"
  fi
done < <(jq -c '.[]' "$work/unique.json")

jq -s . "$updates" >"$work/updates.json"
if [[ "$(jq length "$work/updates.json")" == 0 ]]; then
  log::info "the main pins are already at the upstream tips"
  echo "pr="
  exit 0
fi

# Base the branch on the tip of main. A branch left behind without an open
# pull request is removed so the push starts from main again.
git -C "$ROOT" fetch -q origin main
git -C "$ROOT" checkout -q -B "$branch" FETCH_HEAD
mapfile -t files < <(jq -r '.[].file' "$work/updates.json" | sort -u)
for rel in "${files[@]}"; do
  jq --arg file "$rel" --slurpfile all "$work/updates.json" '
    ($all[0] | map(select(.file == $file))) as $u
    | if has("tree") then
        (.tree.name) as $tn
        | ([$u[] | select(.kind == "tree" and .name == $tn) | .new] | .[0]) as $new
        | if $new then .tree.sha = $new else . end
      else . end
    | .feeds = ((.feeds // []) | map(
        .name as $fn
        | ([$u[] | select(.kind == "feed" and .name == $fn) | .new] | .[0]) as $new
        | if $new then .sha = $new else . end))' "$ROOT/$rel" >"$work/updated.json"
  cat "$work/updated.json" >"$ROOT/$rel"
done

if git -C "$ROOT" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
  git -C "$ROOT" push -q origin --delete "$branch"
fi
git -C "$ROOT" add -- "${files[@]}"
git -C "$ROOT" -c user.name="$commit_name" -c user.email="$commit_email" \
  commit -q -m "Update the main pins to the upstream tips"
git -C "$ROOT" push -q origin "$branch"

{
  echo "上流の先端に合わせて main の pins を更新する。"
  echo
  jq -r '.[] | "- `\(.file)`: \(.name) `\(.old[0:12])` → `\(.new[0:12])`"' "$work/updates.json"
} >"$work/body.md"
number="$(jq -n --arg title "Update the main pins to the upstream tips" --rawfile body "$work/body.md" \
  --arg head "$branch" --arg base main \
  '{title: $title, body: $body, head: $head, base: $base}' |
  gh api "repos/$repo/pulls" --input - --jq .number)"
[[ "$number" =~ ^[0-9]+$ ]] || log::die "could not read the new pull request number: $number"
log::info "opened #$number from $branch ($(jq length "$work/updates.json") update(s))"
echo "pr=$number"
