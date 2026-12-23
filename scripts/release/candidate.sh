#!/usr/bin/env bash
# Decide whether a build has a main release to promote to sealed (DESIGN §3).
# Prints one JSON object:
#   {build, status: promote|blocked|done|none, main_tag?, sealed_tag?, ...}
#   promote  the newest main release that is at least LAG_DAYS old and has
#            had no bug Issue filed since it was published
#   blocked  that release has a bug Issue filed since it was published
#   done     that release was already promoted (its sealed tag exists)
#   none     no main release is old enough yet (or one is missing assets)
# The sealed tag keeps the stamp and run id of the main release:
#   <build>-main-<stamp>-<runid> -> <build>-sealed-<stamp>-<runid>
#
# Usage: candidate.sh REPO BUILD    needs GH_TOKEN
#   NOW_EPOCH  overrides the current time (tests)
#   LAG_DAYS   defaults to 7
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 2 ]] || log::die "usage: candidate.sh REPO BUILD"
repo="$1"
build="$2"
now="${NOW_EPOCH:-$(date -u +%s)}"
lag_days="${LAG_DAYS:-7}"
[[ "$now" =~ ^[0-9]+$ ]] || log::die "NOW_EPOCH is not a whole number: $now"
[[ "$lag_days" =~ ^[0-9]+$ ]] || log::die "LAG_DAYS is not a whole number: $lag_days"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gh api --paginate --slurp "repos/$repo/releases?per_page=100" >"$work/rel-pages.json"
jq 'add // []' "$work/rel-pages.json" >"$work/releases.json"
# A bug filed by anyone counts; pull requests are not issues.
gh api --paginate --slurp "repos/$repo/issues?state=all&labels=bug&per_page=100" >"$work/issue-pages.json"
jq '[.[][]] | map(select(has("pull_request") | not))' "$work/issue-pages.json" >"$work/issues.json"

jq -c --arg b "$build" --argjson now "$now" --argjson lag_days "$lag_days" --slurpfile issues "$work/issues.json" --slurpfile rels "$work/releases.json" '
  ([$issues[0][] | .created_at | fromdateiso8601] | max // 0) as $last_bug
  | [$rels[0][]
     | select(.draft | not)
     | select(.tag_name | startswith($b + "-main-"))
     | (.tag_name | ltrimstr($b + "-main-")) as $suffix
     | select($suffix | test("^[0-9]{8}T[0-9]{6}Z-[0-9]+$"))
     | (.published_at | fromdateiso8601) as $pub
     | select(($now - $pub) >= ($lag_days * 86400))
     | select(([.assets[]?.name] | contains(["freshness.json", "image-report.json", "sha256sums"])))]
  | sort_by(.tag_name | ltrimstr($b + "-main-") | capture("^(?<s>[0-9]{8}T[0-9]{6}Z)-(?<r>[0-9]+)$") | [.s, (.r | tonumber)])
  | last
  | if . == null then {build: $b, status: "none"}
    else
      . as $c
      | ($b + "-sealed-" + ($c.tag_name | ltrimstr($b + "-main-"))) as $sealed
      | if ($rels[0] | any(.tag_name == $sealed)) then
          {build: $b, status: "done", main_tag: $c.tag_name, sealed_tag: $sealed}
        elif $last_bug >= ($c.published_at | fromdateiso8601) then
          {build: $b, status: "blocked", main_tag: $c.tag_name, sealed_tag: $sealed,
           published_at: $c.published_at, reason: "a bug Issue was filed after this main release"}
        else
          {build: $b, status: "promote", main_tag: $c.tag_name, sealed_tag: $sealed,
           published_at: $c.published_at, assets: ($c.assets | length)}
        end
    end
' "$work/releases.json" >"$work/out.json"
cat "$work/out.json"
