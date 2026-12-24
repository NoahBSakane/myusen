#!/usr/bin/env bash
# Paths changed by the security commits between two commits, one per line:
# commits whose message names a CVE, an advisory, security or a vulnerability,
# limited to paths that can end up in one of our images. A path of a package
# counts when the package directory's name matches an installed name, or when
# its Makefile defines an installed package (gnutls -> libgnutls). A path
# whose package cannot be told counts too.
#
# Usage: security-paths.sh REPO BASE HEAD LAYOUT COMPARE_JSON INSTALLED_JSON RULES_JSON
#   COMPARE_JSON is the compare response for BASE...HEAD. Uses gh api and jq.
# SPDX-License-Identifier: MIT

set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/common.sh"

[[ $# -eq 7 ]] || log::die "usage: security-paths.sh REPO BASE HEAD LAYOUT COMPARE_JSON INSTALLED_JSON RULES_JSON"
repo="$1" base="$2" head="$3" layout="$4" cmp="$5" installed="$6" rules="$7"
watch="$(myusen::root)/scripts/watch"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

q() { jq -L "$watch" --arg layout "$layout" --slurpfile inst "$installed" --slurpfile rules "$rules" "$@"; }

# --- commits: compare lists the first 250; past that, page through all ----

total="$(jq -r '.total_commits // (.commits // [] | length)' "$cmp")"
jq -c '.commits // [] | .[] | {sha, message: .commit.message}' "$cmp" >"$work/commits.jsonl"
if (( $(wc -l <"$work/commits.jsonl") < total )); then
  : >"$work/commits.jsonl"
  for ((page = 1; ; page++)); do
    gh api "repos/$repo/compare/$base...$head?per_page=100&page=$page" >"$work/page.json"
    (( $(jq '.commits // [] | length' "$work/page.json") > 0 )) || break
    jq -c '.commits[] | {sha, message: .commit.message}' "$work/page.json" >>"$work/commits.jsonl"
    (( $(wc -l <"$work/commits.jsonl") < total )) || break
  done
  (( $(wc -l <"$work/commits.jsonl") >= total )) || log::die "$repo: compare listed fewer commits than its total of $total"
fi

# --- packages -------------------------------------------------------------

# fetch API_PATH FILE [json]: 1 when it does not exist. The path stays out of
# the error, because the log is public.
fetch() {
  local accept='application/vnd.github.raw+json'
  if [[ "${3:-}" == json ]]; then accept='application/vnd.github+json'; fi
  if gh api -H "Accept: $accept" "$1" >"$2" 2>"$work/err"; then return 0; fi
  if grep -q 'HTTP 404' "$work/err"; then return 1; fi
  log::die "$repo: cannot read a package file ($(grep -o 'HTTP [0-9]*' "$work/err" | head -n1 || true))"
}

# makefile_state DIR: yes, no or unknown for $work/Makefile of DIR. A build
# only package (golang) and a library staged only as a static one (libmd) are
# unknown: they can end up in what they build.
makefile_state() {
  # shellcheck disable=SC2016  # jq variables, not shell ones
  q -Rsr --arg dir "${1##*/}" 'include "classify"; (test("(?m)^[ \\t]*BUILDONLY[ \\t]*:?=[ \\t]*1")
      or (test("(?m)^define Build/InstallDev") and test("\\.a\\b") and (test("\\.so\\b") | not))) as $buildonly
    | makefile_packages($dir) as $n
    | if installs($n; $inst[0]) then "yes" elif $buildonly or ($n | length) == 0 then "unknown" else "no" end' "$work/Makefile"
}

# package_state PATH: sets state to yes (its package is installed), no, or
# unknown (no Makefile tells).
declare -A dirs=()
package_state() {
  local path="$1" dir answer inc mk
  # shellcheck disable=SC2016  # jq variables, not shell ones
  answer="$(q -n --arg p "$path" 'include "classify"; any(package_dirs($layout; $p)[]; installed_match(.; $inst[0]) | length > 0)')"
  if [[ "$answer" == true ]]; then state=yes; return; fi
  dir="$(dirname -- "$path")"
  while [[ "$dir" != . && "$dir" != package ]]; do
    if [[ -z "${dirs[$dir]:-}" ]]; then
      if fetch "repos/$repo/contents/$dir/Makefile?ref=$head" "$work/Makefile"; then
        answer="$(makefile_state "$dir")"
        # Included .mk files can define packages too (linux-firmware).
        if [[ "$answer" == no ]]; then
          q -Rsr 'include "classify"; makefile_include_dirs' "$work/Makefile" >"$work/incdirs.txt"
          while IFS= read -r inc; do
            fetch "repos/$repo/contents/$dir${inc:+/$inc}?ref=$head" "$work/list.json" json || continue
            jq -r '.[] | select(.type == "file" and (.name | endswith(".mk"))) | .path' "$work/list.json" >"$work/mk.txt"
            while IFS= read -r mk; do
              fetch "repos/$repo/contents/$mk?ref=$head" "$work/one.mk" || continue
              { echo; cat "$work/one.mk"; } >>"$work/Makefile"
            done <"$work/mk.txt"
          done <"$work/incdirs.txt"
          answer="$(makefile_state "$dir")"
        fi
      else
        answer=unknown
      fi
      dirs[$dir]="$answer"
    fi
    if [[ "${dirs[$dir]}" != unknown ]]; then state="${dirs[$dir]}"; return; fi
    dir="$(dirname -- "$dir")"
  done
  state=unknown
}

# --- security commits -----------------------------------------------------

q -r 'include "classify"; select(.message // "" | security_text) | .sha' "$work/commits.jsonl" >"$work/security.txt"
: >"$work/out.txt"
while IFS= read -r commit; do
  gh api --paginate "repos/$repo/commits/$commit?per_page=100" --jq '.files // [] | .[] | .filename, (.previous_filename // empty)' \
    >"$work/files.txt" 2>"$work/err" || log::die "$repo: cannot read a commit ($(grep -o 'HTTP [0-9]*' "$work/err" | head -n1 || true))"
  # shellcheck disable=SC2016  # jq variables, not shell ones
  q -Rr 'include "classify"; select(. != "") | "\(image_path($layout; .; $rules[0]))\t\(.)"' "$work/files.txt" >"$work/graded.txt"
  while IFS=$'\t' read -r kind path; do
    if [[ "$kind" == package ]]; then package_state "$path"; else state="$kind"; fi
    case "$state" in true|yes|unknown) printf '%s\n' "$path" >>"$work/out.txt" ;; esac
  done <"$work/graded.txt"
done <"$work/security.txt"
sort -u "$work/out.txt"
