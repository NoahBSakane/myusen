#!/usr/bin/env bash
# Open or update a pull request that moves the main pins of every build to
# the tip of the tree and feeds they track (DESIGN §2, §3). A feed defined in
# a shared file (builds/_shared/*.json) is updated in that file, unless a
# build replaces the same feed name in its own pins file; a build's own tree
# and feeds are updated in builds/<name>/pins-main.json. Every update goes
# into one pull request from the branch watch/pins, based on the tip of main.
#
# The pins are read from the tip of main after fetching it, and only the sha
# values that changed are replaced, keeping the file format. While a pull
# request from watch/pins is open, the branch is rebuilt from main and force
# pushed when the result differs from its head (upstream tips or main moved),
# and the pull request body is updated; nothing is pushed or started when the
# result has the same content. When main already has the updated pins, the
# open pull request is closed and its branch deleted. A branch left without an
# open pull request is replaced from main.
#
# Prints the GitHub Actions output line pr=<number> when a pull request is
# opened or updated (pr= otherwise). The watch starts PR Build with
# workflow_dispatch for that number, since a pull request made with
# GITHUB_TOKEN gets a pull_request run that waits for approval and does not
# run.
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
wt="$work/repo"
cleanup() {
  git -C "$ROOT" worktree remove --force "$wt" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# Read the pins from the tip of main, after fetching it.
git -C "$ROOT" fetch -q origin main
main_sha="$(git -C "$ROOT" rev-parse FETCH_HEAD)"
git -C "$ROOT" worktree add -q --detach "$wt" "$main_sha"

# Do not stack another pull request on an open one from the update branch;
# an open pull request is updated in place below.
gh api --paginate --slurp "repos/$repo/pulls?state=open&per_page=100" >"$work/pr-pages.json"
jq 'add // []' "$work/pr-pages.json" >"$work/pulls.json"
existing="$(jq -r --arg repo "$repo" --arg branch "$branch" '
  [.[] | select(.head.ref == $branch and (.head.repo.full_name // "") == $repo) | .number]
  | first // empty' "$work/pulls.json")"

# Candidates: each build's tree and own feeds, plus the shared feeds that the
# build actually uses (a feed of the same name in the build's own file wins).
candidates="$work/candidates.jsonl"
: >"$candidates"
while IFS= read -r b; do
  file="$wt/builds/$b/pins-main.json"
  [[ -f "$file" ]] || continue
  rel="builds/$b/pins-main.json"
  jq -c --arg file "$rel" '
    {file: $file, kind: "tree", name: .tree.name, repo: .tree.repo, ref: .tree.ref, sha: .tree.sha}' \
    "$file" >>"$candidates"
  jq -c --arg file "$rel" '.feeds[]? | {file: $file, kind: "feed", name, repo, ref, sha}' \
    "$file" >>"$candidates"
  mapfile -t shared < <(jq -r '.shared // [] | .[]' "$file")
  for s in "${shared[@]}"; do
    sfile="$wt/builds/$s"
    [[ -f "$sfile" ]] || log::die "$rel: shared file builds/$s not found"
    own="$(jq -c '[.feeds[]?.name]' "$file")"
    jq -c --arg file "builds/$s" --argjson own "$own" '
      .feeds[]? | select((.name as $n | $own | index($n)) == null)
      | {file: $file, kind: "feed", name, repo, ref, sha}' "$sfile" >>"$candidates"
  done
done < <(find "$wt/builds" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -printf '%f\n' | LC_ALL=C sort)
jq -s 'unique_by([.file, .kind, .name])' "$candidates" >"$work/unique.json"

declare -A tip_cache=()
TIP=""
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
  TIP="${tip_cache[$key]}"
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
  tip_of "$url" "$ref"
  tip="$TIP"
  if [[ "$tip" != "$old" ]]; then
    jq -cn --arg file "$file" --arg kind "$kind" --arg name "$name" --arg repo "$url" \
      --arg ref "$ref" --arg old "$old" --arg new "$tip" \
      '{file: $file, kind: $kind, name: $name, repo: $repo, ref: $ref, old: $old, new: $new}' >>"$updates"
  fi
done < <(jq -c '.[]' "$work/unique.json")

jq -s . "$updates" >"$work/updates.json"

files=()
if [[ -s "$updates" ]]; then
  mapfile -t files < <(jq -r '.[].file' "$work/updates.json" | sort -u)
fi

# Replace only the sha values of the entries that changed, keeping the file
# format (one line per feed and one for the tree).
for rel in "${files[@]}"; do
  while IFS=$'\t' read -r kind name old new; do
    awk -v kind="$kind" -v name="$name" -v old="$old" -v new="$new" '
      BEGIN {
        escaped = name
        gsub(/[][\\.^$*+?(){}|]/, "\\\\&", escaped)
        name_re = "\"name\"[[:space:]]*:[[:space:]]*\"" escaped "\""
      }
      {
        is_tree = ($0 ~ /"tree"[[:space:]]*:/)
        if (((kind == "tree" && is_tree) || (kind == "feed" && !is_tree)) \
            && $0 ~ name_re && index($0, old)) {
          gsub(old, new)
        }
        print
      }' "$wt/$rel" >"$work/next.json"
    cat "$work/next.json" >"$wt/$rel"
  done < <(jq -r --arg file "$rel" '
    .[] | select(.file == $file) | [.kind, .name, .old, .new] | @tsv' "$work/updates.json")
  while IFS=$'\t' read -r kind name new; do
    if [[ "$kind" == tree ]]; then
      got="$(jq -r --arg name "$name" '.tree | select(.name == $name) | .sha // empty' "$wt/$rel" 2>/dev/null)" || got=""
    else
      got="$(jq -r --arg name "$name" '[.feeds[]? | select(.name == $name) | .sha] | first // empty' "$wt/$rel" 2>/dev/null)" || got=""
    fi
    [[ "$got" == "$new" ]] || log::die "$rel: $name: expected sha $new, got ${got:-nothing}"
  done < <(jq -r --arg file "$rel" '
    .[] | select(.file == $file) | [.kind, .name, .new] | @tsv' "$work/updates.json")
done

changed=false
new_sha="$main_sha"
if [[ -n "$(git -C "$wt" status --porcelain)" ]]; then
  changed=true
  git -C "$wt" add -- "${files[@]}"
  git -C "$wt" -c user.name="$commit_name" -c user.email="$commit_email" \
    commit -q -m "Update the main pins to the upstream tips"
  new_sha="$(git -C "$wt" rev-parse HEAD)"
fi
desired_tree="$(git -C "$wt" rev-parse 'HEAD^{tree}')"

write_body() {
  {
    echo "上流の先端に合わせて main の pins を更新する。"
    echo
    jq -r '.[] | "- `\(.file)`: \(.name) `\(.old[0:12])` → `\(.new[0:12])`"' "$work/updates.json"
  } >"$work/body.md"
}

if [[ -n "$existing" ]]; then
  git -C "$ROOT" fetch -q origin "$branch"
  pr_sha="$(git -C "$ROOT" rev-parse FETCH_HEAD)"
  pr_tree="$(git -C "$ROOT" rev-parse "$pr_sha^{tree}")"
  if [[ "$desired_tree" == "$pr_tree" ]]; then
    log::info "#$existing is already up to date from $branch"
    echo "pr="
    exit 0
  fi
  if [[ "$changed" == true ]]; then
    write_body
    git -C "$wt" push -q --force origin "$new_sha:refs/heads/$branch"
    git -C "$ROOT" update-ref "refs/heads/$branch" "$new_sha"
    jq -n --rawfile body "$work/body.md" '{body: $body}' |
      gh api -X PATCH "repos/$repo/pulls/$existing" --input - >/dev/null
    log::info "updated #$existing from $branch ($(jq length "$work/updates.json") update(s))"
    echo "pr=$existing"
  else
    # The updated pins are already on main, so the pull request has nothing
    # left to merge. Close it without a comment and remove its branch.
    jq -n '{state: "closed"}' |
      gh api -X PATCH "repos/$repo/pulls/$existing" --input - >/dev/null
    git -C "$ROOT" push -q origin --delete "$branch"
    git -C "$ROOT" update-ref -d "refs/heads/$branch"
    log::info "#$existing is already in main; closed"
    echo "pr="
  fi
  exit 0
fi

if [[ "$changed" != true ]]; then
  log::info "the main pins are already at the upstream tips"
  echo "pr="
  exit 0
fi

write_body
git -C "$wt" push -q --force origin "$new_sha:refs/heads/$branch"
git -C "$ROOT" update-ref "refs/heads/$branch" "$new_sha"
number="$(jq -n --arg title "Update the main pins to the upstream tips" --rawfile body "$work/body.md" \
  --arg head "$branch" --arg base main \
  '{title: $title, body: $body, head: $head, base: $base}' |
  gh api -X POST "repos/$repo/pulls" --input - --jq .number)"
[[ "$number" =~ ^[0-9]+$ ]] || log::die "could not read the new pull request number: $number"
log::info "opened #$number from $branch ($(jq length "$work/updates.json") update(s))"
echo "pr=$number"
