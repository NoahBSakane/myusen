# Path and advisory classification of the upstream watch, ported from the old
# builder's classify.py. Grades: S (security), B (a fix to something we
# install), R (behaviour to check), N (other targets only), 要オーナー確認
# (unknown; always shown). Used with: jq -L scripts/watch 'include "classify"; ...'
# SPDX-License-Identifier: MIT

def grade_order: {"N": 0, "B": 1, "R": 2, "S": 3, "要オーナー確認": 4};

def max_grade: if length == 0 then "要オーナー確認"
  else max_by(grade_order[.]) end;

# Package directory candidates of a path, by the layout of the repository.
def package_dirs($layout; $path):
  ($path | split("/")) as $p
  | if $layout == "luci" then
      (if ($p | length) > 2 and ($p[0] | IN("applications", "modules", "themes", "protocols", "libs")) then [$p[1]] else [] end)
    elif $layout == "packages" then
      (if ($p | length) > 2 and ($p[0] | IN("net", "utils", "libs", "multimedia", "lang", "admin", "sound", "kernel", "mail", "devel")) then [$p[1]] else [] end)
    elif $layout == "tree" then
      (if ($p | length) > 3 and $p[0] == "package" then [$p[2]] + (if ($p | length) > 4 then [$p[3]] else [] end) else [] end)
    elif $layout == "nss" then
      (if ($p | length) > 1 then [$p[0]] + (if ($p | length) > 2 then [$p[1]] else [] end) else [] end)
    else [] end;

def installed_match($dir; $installed):
  ($dir | ltrimstr("luci-app-")) as $norm
  | [$installed[] | select(
      . == $dir or startswith($dir + "-") or ($dir | startswith(. + "-"))
      or ($dir == "openssh" and startswith("openssh-"))
      or ($dir == "hostapd" and (. == "hostapd-common" or startswith("wpad-")))
      or ($norm != $dir and . == $norm))]
  | unique;

def classify($layout; $path; $msg; $installed; $rules):
  (($msg + " " + $path) | ascii_downcase) as $l
  | if ($l | test("\\bcve-[0-9]|\\bghsa-|security|vulnerability")) then "S"
    elif ($l | contains("openssh")) then "S"
    elif any($rules.behavior_paths[]; . as $re | $path | test($re)) then "R"
    elif any(($rules.own_targets // [])[]; . as $t | $path | startswith("target/linux/" + $t + "/")) then "R"
    elif any(package_dirs($layout; $path)[]; installed_match(.; $installed) | length > 0) then "B"
    elif any($rules.other_targets[]; . as $t | ("/" + $path + "/") | contains("/" + $t + "/")) then "N"
    else "要オーナー確認" end;

def installed_matches($layout; $paths; $installed):
  [$paths[] | package_dirs($layout; .)[] | installed_match(.; $installed)[]] | unique;

# An OpenWrt security advisory against the installed names.
def advisory_matches($item; $installed; $rules):
  ($item.summary // "") as $summary
  | ([($item.vulnerabilities // [])[] | .package.name? // empty | ascii_downcase] | map(select(. != "")) | unique) as $t0
  | (if ($t0 | length) > 0 then $t0
     else (($summary | capture("^\\s*(?<h>[a-zA-Z0-9][a-zA-Z0-9+._/-]*):\\s")? // {h: ""}).h
           | ascii_downcase | split("/") | map(select(. != ""))) end) as $targets
  | (($summary | capture("^\\s*(?<w>[a-zA-Z0-9][a-zA-Z0-9-]*)")? // {w: ""}).w | ascii_downcase) as $first
  | def word($n): $summary | test("(?<![a-z0-9-])" + ($n | gsub("(?<c>[.+*?()\\[\\]{}|^$\\\\])"; "\\\(.c)")) + "(?![a-z0-9-])"; "i");
    def hit($name; $target):
      ($name | ascii_downcase) as $n
      | $n == $target
        or ($target == "hostapd" and ($n == "hostapd-common" or ($n | startswith("wpad-"))))
        or ($target == "openssh" and ($n | startswith("openssh-")));
    {targets: $targets,
     matched: [$installed[] | . as $name | select(
        if ($targets | length) > 0 then any($targets[]; hit($name; .))
        elif ($rules.generic_advisory_names | index($name | ascii_downcase)) then ($name | ascii_downcase) == $first
        else word($name)
          or ((($name | ascii_downcase) == "hostapd-common" or ($name | startswith("wpad-"))) and word("hostapd"))
          or (($name | startswith("openssh-")) and word("openssh"))
        end)] | unique};
