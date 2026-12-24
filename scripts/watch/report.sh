#!/usr/bin/env bash
# Render the watch's events as an Issue body.
#   report.sh EVENTS_JSON public   everything except S and security advisories
#   report.sh EVENTS_JSON private  S paths and security advisories only;
#                                  prints nothing when there are none
# SPDX-License-Identifier: MIT

set -euo pipefail
[[ $# -eq 2 ]] || { echo "usage: report.sh EVENTS_JSON public|private" >&2; exit 2; }
events="$1" which="$2"

if [[ "$which" == public ]]; then
  jq -r '
    def cell: tostring | gsub("[\r\n]"; " ") | gsub("\\|"; "\\|");
    def glabel: {"S": "セキュリティ", "B": "当方に効く修正", "R": "挙動要確認", "N": "他機種のみ", "要オーナー確認": "要確認"}[.];
    def grades: ["B", "R", "N", "要オーナー確認"];
    [.[] | select(.kind != "ghsa")
         | if .kind == "files" then
             (.paths | length) as $n | .paths |= map(select(.[0] != "S"))
             | select($n == 0 or (.paths | length) > 0)
           else select(.class != "S") end] as $ev
    | ($ev | map(select(.kind == "files"))) as $files
    | ($ev | map(select(.kind != "files"))) as $other
    | [
        "上流の変化: 比べた取り込み元 \($files | length) 件、その他の事象 \($other | length) 件。",
        "セキュリティ分類(S)と勧告は、ここには載せずに別に知らせます。",
        "",
        "| 分類 | 内容 | パス |", "| --- | --- | ---: |",
        (grades[] as $g | "| \($g) | \($g | glabel) | \([$files[].paths[] | select(.[0] == $g)] | length) |"),
        "",
        "### 取り込み元ごと",
        "",
        (if ($files | length) == 0 then "変化なし。" else
          ("| Tier | 取り込み元 | ブランチ | 固定 → 先端 | 先行 | 分類 | 代表(最大3件) |",
           "| --- | --- | --- | --- | ---: | --- | --- |",
           ($files[] | "| \(.tier) | \(.repo | cell) | \(.ref | cell) | `\(.pin[0:12])` → `\(.head[0:12])` | \(.ahead_by) | \([.paths[][0]] | if length == 0 then "—" else max_by({"N":0,"B":1,"R":2,"要オーナー確認":3}[.]) end) | \([.paths[] | select(.[0] != "N") | "\(.[0]) \(.[1] | cell)"][0:3] | if length == 0 then "—" else join("<br>") end) |"))
         end),
        "",
        "### その他の事象",
        "",
        (if ($other | length) == 0 then "該当なし。" else
          ($other[] | "- **\(.class)** \(.kind) \(.source | cell)(\(.repo | cell)): \(.detail // "" | cell)") end)
      ] | .[]' "$events"
else
  jq -r '
    def cell: tostring | gsub("[\r\n]"; " ") | gsub("\\|"; "\\|");
    [.[] | select(.kind == "files") | {repo, ref, paths: [.paths[] | select(.[0] == "S") | .[1]]} | select(.paths | length > 0)] as $s
    | [.[] | select(.kind == "ghsa")] as $g
    | [.[] | select(.kind != "files" and .kind != "ghsa" and .class == "S")] as $o
    | if ($s | length) + ($g | length) + ($o | length) == 0 then empty else
      [
        "セキュリティ分類(S)のパス \([$s[].paths[]] | length) 件、勧告 \($g | length) 件。",
        "",
        "### 勧告(公開・更新が前回の確認より後のもの)",
        "",
        "修正済みかどうかは未判定です。",
        "",
        (if ($g | length) == 0 then "該当なし。" else
          ("| ID | 要約 | 対象パッケージ | 一致したインストール済み名 | 分類 |", "| --- | --- | --- | --- | --- |",
           ($g[] | "| \(if (.url // "" | startswith("https://")) then "[\(.source)](\(.url))" else .source end) | \(.detail | cell) | \(.target_packages | join(", ") | cell) | \(.installed_matches | join(", ") | cell) | \(.class) |")) end),
        "",
        "### S のパス",
        "",
        (if ($s | length) == 0 then "該当なし。" else
          ($s[] | "- \(.repo | cell)(\(.ref | cell)): \(.paths | map(sub("/((patches|files|src)(-[^/]*)?|(backport|pending|hack)-[^/]*|htdocs|luasrc|ucode|root|po)/.*$"; "") | sub("/(Makefile|Config\\.in)$"; "")) | unique | "\(.[0:200] | map(cell) | join(", "))\(if length > 200 then " ほか \(length - 200) 件" else "" end)")") end),
        (if ($o | length) == 0 then empty else ("", "### その他", "", ($o[] | "- \(.kind) \(.source | cell): \(.detail // "" | cell)")) end)
      ] | .[] end' "$events"
fi
