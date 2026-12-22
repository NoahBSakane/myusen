#!/usr/bin/env bash
# List what is on offer as one JSON document, the input of the Pages site
# (DESIGN §9): every build of this repository with its releases per channel,
# newest first, read from the releases of each REPO. A release is recognised
# by its tag, <build>-<channel>-<UTC stamp>-<run id>.
#
# feed.on_pages says whether the kmod feed goes onto the site too: the newest
# release of every channel first, then the older ones, as long as they fit in
# PAGES_BUDGET_MIB (a Pages site may hold 1 GB).
#
# Usage: releases.sh REPO...    needs gh (GH_TOKEN) and curl
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

(($#)) || log::die "usage: releases.sh REPO..."
root="$(myusen::root)"
budget="${PAGES_BUDGET_MIB:-850}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The builds, in directory order, with the texts the page shows.
for d in "$root"/builds/*/; do
  b="$(basename "$d")"
  [[ "$b" == _* || ! -f "$d/build.conf" ]] && continue
  device="$(build::device "$b")"
  dconf="$root/devices/$device/device.conf"
  jq -n --arg build "$b" --arg role "$(conf::get "$d/build.conf" DESCRIPTION)" \
    --arg device "$device" --arg title "$(conf::get "$dconf" DESCRIPTION)" --arg note "$(conf::get "$dconf" NOTE)" \
    '{build: $build, role: $role, device: $device, title: $title, note: $note}'
done | jq -s . >"$work/builds.json"

# One line per release that belongs to a build. A repository that does not
# exist (yet) has nothing to offer; any other failure stops here, so that a
# hiccup of the API never empties a part of the page.
: >"$work/releases.jsonl"
for repo in "$@"; do
  if ! gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[]' >"$work/raw" 2>"$work/err"; then
    if grep -q 'HTTP 404' "$work/err"; then log::warn "$repo: not found, skipped"; continue; fi
    cat "$work/err" >&2
    log::die "$repo: cannot list the releases"
  fi
  jq -c --arg repo "$repo" --slurpfile builds "$work/builds.json" '
    select(.draft | not)
    | (.tag_name | capture("^(?<build>.+)-(?<channel>sealed|main|lab)-(?<stamp>[0-9]{8}T[0-9]{6}Z)-(?<run>[0-9]+)$")) as $t
    | select($builds[0] | any(.build == $t.build))
    | $t + {repo: $repo, tag: .tag_name, url: .html_url, target: .target_commitish,
            assets: [.assets[] | {name, size, url: .browser_download_url, sha256: ((.digest // "") | ltrimstr("sha256:"))}]}' \
    "$work/raw" >>"$work/releases.jsonl"
done

# asset NAME: print a small JSON asset of the release in $rel.
asset() {
  local url
  url="$(jq -r --arg n "$1" '.assets[] | select(.name == $n) | .url' <<<"$rel")"
  [[ -n "$url" ]] || { log::warn "$(jq -r .tag <<<"$rel"): no $1, skipped"; return 1; }
  curl -fsSL --retry 5 --retry-all-errors "$url" || log::die "cannot download $url"
}

while IFS= read -r rel; do
  # A release without these was not made by build.yml.
  has='[.assets[].name] | contains(["freshness.json", "image-report.json"])'
  jq -e "$has" <<<"$rel" >/dev/null || { log::warn "$(jq -r .tag <<<"$rel"): not a build release, skipped"; continue; }
  asset freshness.json >"$work/freshness.json"
  asset image-report.json >"$work/image.json"
  jq -c --slurpfile f "$work/freshness.json" --slurpfile i "$work/image.json" '
    def asset(cond): first(.assets[] | select(.name | cond)) // null;
    {build, channel, tag, repo, url,
     published: (.stamp | strptime("%Y%m%dT%H%M%SZ") | mktime | todate),
     kernel: $f[0].versions.kernel,
     tree: ($f[0].tree | {name, repo, ref, sha, commit_time}),
     builder: ($f[0].builder // {repo, sha: .target}),
     image: (asset(. == $i[0].image) + {size_mib: $i[0].size_mib, limit_mib: $i[0].limit_mib}),
     initramfs: asset(test("-initramfs")),
     checksums: asset(. == "sha256sums"),
     feed: asset(. == "kmod-feed.tar.zst")}' <<<"$rel"
done <"$work/releases.jsonl" >"$work/items.jsonl"

jq -s --slurpfile builds "$work/builds.json" --argjson budget "$budget" '
  ["sealed", "main", "lab"] as $channels
  | . as $items
  | ($builds[0] | map(. as $b
      | . + {channels: ($channels | map(. as $c
          | {key: $c, value: ($items | map(select(.build == $b.build and .channel == $c)) | sort_by(.published) | reverse)})
          | from_entries)})) as $all
  # The packages are compressed already: unpacked, a feed is a little larger
  # than its archive (4 to 6 % so far; 10 % is allowed for).
  | (reduce ([$all[] | .channels | to_entries[] | .key as $c | .value | to_entries[]
              | select(.value.feed) | {rank: .key, order: ($channels | index($c)), tag: .value.tag, size: (.value.feed.size * 1.1)}]
             | sort_by(.rank, .order)[]) as $x ({used: 0, tags: []};
       if .used + $x.size <= $budget * 1048576 then {used: (.used + $x.size), tags: (.tags + [$x.tag])} else . end)
     | .tags) as $fit
  | {builds: ($all | map(.channels |= map_values(map(
       .tag as $t | if .feed then .feed.on_pages = ($fit | any(. == $t)) else . end))))}' "$work/items.jsonl"
