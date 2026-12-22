#!/usr/bin/env bash
# Tests for the build and check scripts. Each case builds a throwaway repo
# root (a copy of scripts/ plus fixture features/devices/builds) and runs the
# real scripts against it. Usage: scripts/tests/run.sh
# SPDX-License-Identifier: MIT

set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd -- "$HERE/../.." && pwd)"
pass=0 fail=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
ng() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [[ -z "${2:-}" ]] || printf '     %s\n' "$2"; }

SHA_A=1111111111111111111111111111111111111111
SHA_B=2222222222222222222222222222222222222222

# fixture ROOT: device "dev" on tree "t1", feeds f1 (shared) and f2.
fixture() {
  local r
  r="$(mktemp -d)"
  cp -R "$SRC/scripts" "$r/"
  mkdir -p "$r/devices/dev" "$r/builds/_shared" "$r/builds/b1" "$r/features"
  printf 'TREE=t1\nTARGET=x\nSUBTARGET=y\nPROFILE=dev\nIMAGE_GLOB=*-dev-sysupgrade.bin\nIMAGE_LIMIT_MIB=1\n' >"$r/devices/dev/device.conf"
  printf 'CONFIG_TARGET_x=y\nCONFIG_TARGET_x_y_DEVICE_dev=y\n' >"$r/devices/dev/config"
  printf '{"feeds":[{"name":"f1","repo":"https://e/f1.git","ref":"m","sha":"%s"}]}\n' "$SHA_A" >"$r/builds/_shared/feeds.json"
  printf '{"tree":{"name":"t1","repo":"https://e/t1.git","ref":"m","sha":"%s"},"shared":["_shared/feeds.json"],"feeds":[{"name":"f2","repo":"https://e/f2.git","ref":"m","sha":"%s"}]}\n' "$SHA_A" "$SHA_B" >"$r/builds/b1/pins-main.json"
  printf 'DEVICE=dev\nFEATURES=a b\n' >"$r/builds/b1/build.conf"
  mkdir -p "$r/features/a" "$r/features/b"
  printf 'TREES=t1\n' >"$r/features/a/feature.conf"
  printf 'TREES=t1 t2\nNEEDS_FEEDS=f2\n' >"$r/features/b/feature.conf"
  printf 'curl\nfoo=m\n# comment\n' >"$r/features/a/packages.txt"
  printf 'CONFIG_PACKAGE_curl=y\n# CONFIG_PACKAGE_bar is not set\nCONFIG_STR="x y"\n' >"$r/features/b/config"
  printf '%s\n' "$r"
}

# --- pins ---------------------------------------------------------------
r="$(fixture)"
out="$("$r/scripts/build/pins.sh" b1 2>&1)"
if jq -e '.tree.name == "t1" and ([.feeds[].name] == ["f1","f2"])' <<<"$out" >/dev/null; then ok "pins: shared feeds merged"; else ng "pins: shared feeds merged" "$out"; fi
printf '{"tree":{"name":"t1","repo":"r","ref":"m","sha":"main"},"feeds":[]}\n' >"$r/builds/b1/pins-main.json"
if "$r/scripts/build/pins.sh" b1 >/dev/null 2>&1; then ng "pins: branch name instead of SHA rejected"; else ok "pins: branch name instead of SHA rejected"; fi
printf '{"tree":{"name":"t1","repo":"r","ref":"m","sha":"%s"},"shared":["_shared/feeds.json"],"feeds":[{"name":"f1","repo":"https://fork/f1.git","ref":"x","sha":"%s"}]}\n' "$SHA_A" "$SHA_B" >"$r/builds/b1/pins-main.json"
out="$("$r/scripts/build/pins.sh" b1)"
if jq -e '.feeds | length == 1 and .[0].repo == "https://fork/f1.git"' <<<"$out" >/dev/null; then ok "pins: build feed replaces shared feed of the same name"; else ng "pins: build feed replaces shared feed" "$out"; fi
rm -rf "$r"

# --- compose ------------------------------------------------------------
r="$(fixture)"
out="$("$r/scripts/build/compose.sh" b1 2>&1)"
if grep -qx $'CONFIG_PACKAGE_foo\tm\tfeatures/a' <<<"$out" && grep -qx $'CONFIG_PACKAGE_bar\tn\tfeatures/b' <<<"$out" \
   && [[ "$(grep -c '^CONFIG_PACKAGE_curl' <<<"$out")" == 1 ]]; then ok "compose: packages and config merged, duplicates folded"
else ng "compose: packages and config merged" "$out"; fi
printf 'CONFIG_PACKAGE_foo=y\n' >>"$r/features/b/config"
if out="$("$r/scripts/build/compose.sh" b1 2>&1)"; then ng "compose: y/m conflict stops" "$out"
elif grep -q 'conflict: CONFIG_PACKAGE_foo' <<<"$out"; then ok "compose: y/m conflict stops"
else ng "compose: y/m conflict stops" "$out"; fi
rm -rf "$r"

r="$(fixture)"
printf 'TREES=t2\n' >"$r/features/a/feature.conf"
if "$r/scripts/build/compose.sh" b1 >/dev/null 2>&1; then ng "compose: feature for another tree rejected"; else ok "compose: feature for another tree rejected"; fi
rm -rf "$r"

r="$(fixture)"
printf 'DEVICE=dev\nFEATURES=a b nope\n' >"$r/builds/b1/build.conf"
if "$r/scripts/build/compose.sh" b1 >/dev/null 2>&1; then ng "compose: unknown feature rejected"; else ok "compose: unknown feature rejected"; fi
rm -rf "$r"

r="$(fixture)"
sed -i 's/"name":"f2"/"name":"f3"/' "$r/builds/b1/pins-main.json"
if "$r/scripts/build/compose.sh" b1 >/dev/null 2>&1; then ng "compose: missing feed rejected"; else ok "compose: missing feed rejected"; fi
rm -rf "$r"

r="$(fixture)"
printf 'curl\nnot a package!\n' >"$r/features/a/packages.txt"
if "$r/scripts/build/compose.sh" b1 >/dev/null 2>&1; then ng "compose: malformed packages.txt rejected"; else ok "compose: malformed packages.txt rejected"; fi
rm -rf "$r"

# --- config check -------------------------------------------------------
r="$(fixture)"
"$r/scripts/build/compose.sh" b1 >"$r/req.tsv"
good=$'CONFIG_TARGET_x=y\nCONFIG_TARGET_x_y_DEVICE_dev=y\nCONFIG_PACKAGE_curl=y\nCONFIG_PACKAGE_foo=y\nCONFIG_PACKAGE_bar=y\nCONFIG_STR="x y"'
printf '%s\n' "$good" >"$r/.config"
if out="$("$r/scripts/check/config.sh" "$r/req.tsv" "$r/.config" 2>&1)" && grep -q 'notice: CONFIG_PACKAGE_foo=m' <<<"$out"; then
  ok "config: kept symbols pass, m->y and n->y are notices"
else ng "config: kept symbols pass" "$out"; fi
printf '%s\n' "$good" | sed '/PACKAGE_curl/d' >"$r/.config"
if out="$("$r/scripts/check/config.sh" "$r/req.tsv" "$r/.config" 2>&1)"; then ng "config: dropped =y fails" "$out"
elif grep -q 'dropped: CONFIG_PACKAGE_curl=y' <<<"$out"; then ok "config: dropped =y fails"; else ng "config: dropped =y fails" "$out"; fi
printf '%s\n' "$good" | sed 's/^CONFIG_STR=.*/CONFIG_STR="z"/' >"$r/.config"
if "$r/scripts/check/config.sh" "$r/req.tsv" "$r/.config" >/dev/null 2>&1; then ng "config: changed string fails"; else ok "config: changed string fails"; fi
{ printf '%s\n' "$good"; echo 'CONFIG_TARGET_x_y_DEVICE_other=y'; } >"$r/.config"
if "$r/scripts/check/config.sh" "$r/req.tsv" "$r/.config" >/dev/null 2>&1; then ng "config: two devices fail"; else ok "config: two devices fail"; fi
rm -rf "$r"

# --- image check --------------------------------------------------------
r="$(fixture)"
mkdir -p "$r/ow/.myusen" "$r/ow/bin/targets/x/y"
"$r/scripts/build/compose.sh" b1 >"$r/ow/.myusen/requested.tsv"
head -c 1000 /dev/zero >"$r/ow/bin/targets/x/y/openwrt-x-y-dev-sysupgrade.bin"
printf 'curl 8.0-r1\nfoo 1-r1\nbase-files 1-r1\n' >"$r/ow/bin/targets/x/y/openwrt-x-y-dev.manifest"
if out="$("$r/scripts/check/image.sh" b1 "$r/ow" 2>&1)" && jq -e '.within_limit and (.missing == [])' "$r/ow/.myusen/image-report.json" >/dev/null; then
  ok "image: small image with every =y package passes"
else ng "image: passes" "$out"; fi
head -c 2000000 /dev/zero >"$r/ow/bin/targets/x/y/openwrt-x-y-dev-sysupgrade.bin"
if "$r/scripts/check/image.sh" b1 "$r/ow" >/dev/null 2>&1; then ng "image: over the limit fails"; else ok "image: over the limit fails"; fi
head -c 1000 /dev/zero >"$r/ow/bin/targets/x/y/openwrt-x-y-dev-sysupgrade.bin"
printf 'foo 1-r1\n' >"$r/ow/bin/targets/x/y/openwrt-x-y-dev.manifest"
if out="$("$r/scripts/check/image.sh" b1 "$r/ow" 2>&1)"; then ng "image: missing =y package fails" "$out"
elif grep -q 'not in the image: curl' <<<"$out"; then ok "image: missing =y package fails"; else ng "image: missing =y package fails" "$out"; fi
printf 'curl8 8.0-r1\nfoo 1-r1\n' >"$r/ow/bin/targets/x/y/openwrt-x-y-dev.manifest"
if out="$("$r/scripts/check/image.sh" b1 "$r/ow" 2>&1)"; then ok "image: a package named with its ABI version counts"
else ng "image: a package named with its ABI version counts" "$out"; fi
printf 'curlx 8.0-r1\nfoo 1-r1\n' >"$r/ow/bin/targets/x/y/openwrt-x-y-dev.manifest"
if "$r/scripts/check/image.sh" b1 "$r/ow" >/dev/null 2>&1; then ng "image: another package with the same start does not count"
else ok "image: another package with the same start does not count"; fi
rm -rf "$r"

# --- ledger -------------------------------------------------------------
if python3 "$SRC/scripts/ledger/ledger.py" validate >/dev/null; then ok "ledger: repository ledger is valid"; else ng "ledger: repository ledger is valid"; fi
t="$(mktemp -d)"
p="devices/buffalo_wxr-1900dhp2/patches/tree/0001-bcm53xx-add-Buffalo-WXR-1900DHP2.patch"
printf '%s\tmerged\n' "$p" >"$t/patches.tsv"
if [[ "$(python3 "$SRC/scripts/ledger/ledger.py" closable --patches "$t/patches.tsv")" == "wxr_1900dhp2-device" ]]; then
  ok "ledger: merged patch makes its entry closable"
else ng "ledger: merged patch makes its entry closable"; fi
cat >"$t/bad.yaml" <<'YAML'
entries:
  - id: x
    tier: 9
YAML
if python3 "$SRC/scripts/ledger/ledger.py" validate "$t/bad.yaml" >/dev/null 2>&1; then ng "ledger: invalid entry rejected"; else ok "ledger: invalid entry rejected"; fi
rm -rf "$t"

# --- watch --------------------------------------------------------------
# Classification, ported from the old watch.
cls() { jq -rn -L "$SRC/scripts/watch" --slurpfile r "$SRC/scripts/watch/rules.json" --arg l "$1" --arg p "$2" --argjson i "$3" \
  'include "classify"; classify($l; $p; ""; $i; $r[0] + {own_targets: ["qualcommax"]})'; }
c_ok=1
while IFS='|' read -r want layout path inst; do
  got="$(cls "$layout" "$path" "$inst")"
  [[ "$got" == "$want" ]] || { c_ok=0; ng "watch: $path -> $want" "got $got"; }
done <<'CASES'
S|packages|net/openssh/Makefile|[]
S|tree|package/libs/openssl/patches/001-security-fix.patch|[]
R|tree|package/base-files/files/lib/upgrade/common.sh|[]
R|tree|target/linux/qualcommax/patches-7.3/0001-x.patch|[]
R|nss|qca-nss-drv/Makefile|[]
B|packages|net/tailscale/Makefile|["tailscale"]
B|luci|applications/luci-app-sqm/htdocs/x.js|["luci-app-sqm"]
B|tree|package/network/services/hostapd/Makefile|["wpad-openssl"]
N|tree|target/linux/realtek/dts/x.dts|[]
要オーナー確認|tree|include/kernel-version.mk|[]
CASES
((c_ok)) && ok "watch: path classification (10 cases)"
if [[ "$(jq -cn -L "$SRC/scripts/watch" --slurpfile r "$SRC/scripts/watch/rules.json" 'include "classify";
  [advisory_matches({summary: "hostapd: crash"}; ["wpad-openssl", "dnsmasq"]; $r[0]).matched,
   advisory_matches({summary: "wget: uses curl internally"}; ["curl"]; $r[0]).matched,
   advisory_matches({summary: "x", vulnerabilities: [{package: {name: "dnsmasq"}}]}; ["dnsmasq", "curl"]; $r[0]).matched]')" \
   == '[["wpad-openssl"],[],["dnsmasq"]]' ]]; then ok "watch: advisory matching"; else ng "watch: advisory matching"; fi

# watch.sh end to end against a fake gh.
r="$(fixture)"
H1=3333333333333333333333333333333333333333
mkdir -p "$r/ledger" "$r/fakebin" "$r/fx" "$r/tree" "$r/devices/dev/patches/tree"
printf '{"tree":{"name":"t1","repo":"https://github.com/o/tree.git","ref":"m","sha":"%s"},"feeds":[{"name":"packages","repo":"https://github.com/openwrt/packages.git","ref":"master","sha":"%s"}]}\n' "$SHA_A" "$SHA_B" >"$r/builds/b1/pins-main.json"
printf '{"sources":[]}\n' >"$r/scripts/watch/sources.json"
printf 'hello\nworld\n' >"$r/tree/file.txt"
cat >"$r/devices/dev/patches/tree/0001.patch" <<'PATCH'
--- a/file.txt
+++ b/file.txt
@@ -1 +1,2 @@
 hello
+world
PATCH
cat >"$r/ledger/ledger.yaml" <<YAML
entries:
  - id: a-pr
    tier: 1
    kind: feed
    source: {repo: https://github.com/o/tree}
    used_by: [b1]
    reason: r
    upstream: u
    upstream_check: "pr: https://github.com/up/x/pull/7"
    drop_when: d
    status: open
    opened: 2026-12-17
  - id: b-patch
    tier: own
    kind: patch
    source: {patch: devices/dev/patches/tree/0001.patch}
    used_by: [b1]
    reason: r
    upstream: u
    upstream_check: "patch: devices/dev/patches/tree/0001.patch"
    drop_when: d
    status: open
    opened: 2026-12-17
YAML
fx() { printf '%s' "$2" >"$r/fx/$(tr '/?&=.' '_____' <<<"$1").json"; }
fx "repos/o/tree" '{"full_name":"o/tree","archived":false}'
fx "repos/o/tree/commits/m" "{\"sha\":\"$H1\"}"
fx "repos/o/tree/compare/$SHA_A...$H1" '{"status":"ahead","ahead_by":2,"files":[{"filename":"target/linux/x/a.c"},{"filename":"target/linux/realtek/b"},{"filename":"package/network/services/dnsmasq/Makefile"}]}'
fx "repos/openwrt/packages" '{"full_name":"openwrt/packages","archived":false}'
fx "repos/openwrt/packages/commits/master" "{\"sha\":\"$SHA_B\"}"
fx "repos/up/x/pulls/7" '{"state":"closed","merged":true}'
fx "repos/openwrt/openwrt/security-advisories?per_page=100&page=1" '[{"ghsa_id":"GHSA-old","summary":"curl: x","updated_at":"2026-01-01T00:00:00Z","html_url":"https://github.com/advisories/GHSA-old"},{"ghsa_id":"GHSA-new","summary":"dnsmasq: overflow","updated_at":"2026-12-17T00:00:00Z","html_url":"https://github.com/advisories/GHSA-new"}]'
cat >"$r/fakebin/gh" <<'GH'
#!/usr/bin/env bash
[[ "$1" == api ]] && shift
path="" jqx=""
while [[ $# -gt 0 ]]; do
  case "$1" in -X|-H|--input) shift 2 ;; --jq) jqx="$2"; shift 2 ;; *) path="$1"; shift ;; esac
done
f="$FX/$(tr '/?&=.' '_____' <<<"$path").json"
[[ -f "$f" ]] || { echo "fake gh: no fixture for $path" >&2; exit 1; }
if [[ -n "$jqx" ]]; then jq -r "$jqx" "$f"; else cat "$f"; fi
GH
chmod +x "$r/fakebin/gh"
printf 'dnsmasq\n' >"$r/installed.txt"
echo '{"snapshot":{"ghsa":{"GHSA-old":"2026-01-01T00:00:00Z"}}}' >"$r/prior.json"
if out="$(FX="$r/fx" PATH="$r/fakebin:$PATH" "$r/scripts/watch/watch.sh" --out "$r/out" --state "$r/prior.json" --installed "$r/installed.txt" --tree "t1=$r/tree" 2>&1)"; then
  ev="$r/out/events.json"
  if jq -e '
      (map(select(.kind == "files"))[0] | .class == "R" and (.paths | map(.[0]) | sort) == ["B", "N", "R"])
      and (map(select(.kind == "ledger_landed") | .source) | sort) == ["a-pr", "b-patch"]
      and (map(select(.kind == "ghsa") | .source) == ["GHSA-new"])
      and (map(select(.kind == "ghsa"))[0].class == "要オーナー確認")' "$ev" >/dev/null \
     && [[ "$(tr '\n' ' ' <"$r/out/closable.txt")" == "a-pr b-patch " ]] \
     && ! grep -q GHSA "$r/out/public.md" && grep -q GHSA-new "$r/out/private.md" \
     && jq -e '.changed == true' "$r/out/result.json" >/dev/null; then
    ok "watch: end to end (classify, ledger checks, advisories, public/private split)"
  else ng "watch: end to end" "$(cat "$ev" "$r/out/closable.txt" "$r/out/public.md" "$r/out/private.md")"; fi
  cp "$r/out/state.json" "$r/prior2.json"
  if out="$(FX="$r/fx" PATH="$r/fakebin:$PATH" "$r/scripts/watch/watch.sh" --out "$r/out2" --state "$r/prior2.json" --installed "$r/installed.txt" --tree "t1=$r/tree" 2>&1)" \
     && jq -e '.changed == false' "$r/out2/result.json" >/dev/null && ! jq -e 'any(.kind == "ghsa")' "$r/out2/events.json" >/dev/null; then
    ok "watch: unchanged upstream gives the same digest"
  else ng "watch: unchanged upstream gives the same digest" "$out"; fi
  cp "$r/ledger/ledger.yaml" "$r/l.yaml"
  if python3 "$r/scripts/ledger/ledger.py" close "$r/l.yaml" --id a-pr b-patch --reason landed --date 2026-12-18 >/dev/null \
     && grep -q '0 open' <<<"$(python3 "$r/scripts/ledger/ledger.py" validate "$r/l.yaml")"; then ok "ledger: close keeps the file valid"
  else ng "ledger: close keeps the file valid"; fi
else ng "watch: end to end" "$out"; fi
rm -rf "$r"

# --- image comparison -----------------------------------------------------
t="$(mktemp -d)"
mkimg() { # NAME KVER "P:a V:1 ..." uci-defaults-file
  local d="$t/$1"
  mkdir -p "$d/rootfs/lib/apk/db" "$d/rootfs/lib/modules/$2" "$d/rootfs/etc/uci-defaults" "$d/tar/sysupgrade-dev"
  printf '%s\n' "$3" | tr ' ' '\n' >"$d/rootfs/lib/apk/db/installed"
  : >"$d/rootfs/etc/uci-defaults/$4"
  mksquashfs "$d/rootfs" "$d/tar/sysupgrade-dev/root" -quiet -noappend >/dev/null
  head -c 2048 /dev/zero >"$d/tar/sysupgrade-dev/kernel"
  tar -cf "$t/$1.bin" -C "$d/tar" sysupgrade-dev
}
mkimg ours 7.3.1 "P:base-files V:1 P:curl V:8 P:openssh-server V:10" 10-a
mkimg theirs 7.3.0 "P:base-files V:1 P:curl V:7 P:dropbear V:2" 20-b
if out="$("$SRC/scripts/check/compare.sh" "$t/ours.bin" "$t/theirs.bin" 2>&1)" \
   && grep -q '| カーネルの版 | 7.3.1 | 7.3.0 |' <<<"$out" && grep -q '自前だけ (1): openssh-server' <<<"$out" \
   && grep -q '上流だけ (1): dropbear' <<<"$out" && grep -q 'curl 7→8' <<<"$out"; then ok "compare: packages, versions and kernel"
else ng "compare: packages, versions and kernel" "$out"; fi
rm -rf "$t"

# --- plan -----------------------------------------------------------------
r="$(fixture)"
mkdir -p "$r/builds/b2"
printf 'DEVICE=dev\nFEATURES=a\n' >"$r/builds/b2/build.conf"
cp "$r/builds/b1/pins-main.json" "$r/builds/b2/pins-main.json"
cp "$r/builds/b1/pins-main.json" "$r/builds/b2/pins-lab.json"
if [[ "$("$r/scripts/build/plan.sh")" == 'builds=["b1","b2"]' && "$("$r/scripts/build/plan.sh" "" lab)" == 'builds=["b2"]' ]]; then
  ok "plan: only the builds with pins for the channel"
else ng "plan: only the builds with pins for the channel"; fi
if "$r/scripts/build/plan.sh" b1 lab >/dev/null 2>&1; then ng "plan: a build without pins for the channel fails"
else ok "plan: a build without pins for the channel fails"; fi
rm -rf "$r"

# --- pages ----------------------------------------------------------------
# Two repositories behind a fake gh; the assets are file:// URLs. o/src has two
# main releases of b1 (and one of a build that is gone), o/lab has one lab
# release, o/gone does not exist.
r="$(fixture)"
printf 'DESCRIPTION=Dev <1>\nNOTE=trial\n' >>"$r/devices/dev/device.conf"
mkdir -p "$r/fakebin" "$r/as/packages" "$r/api"
printf 'index' >"$r/as/packages/packages.adb"
printf 'k' >"$r/as/packages/kernel-1~ab-r1.apk"
tar -C "$r/as" -cf - packages | zstd -q -o "$r/as/kmod-feed.tar.zst"
printf '{"image":"dev.bin","size_mib":1.5,"limit_mib":40}\n' >"$r/as/image-report.json"
printf '{"tree":{"name":"t1","repo":"https://e/t1.git","ref":"m","sha":"%s","commit_time":"2026-12-01T00:00:00+01:00"},"versions":{"kernel":"6.1~ab-r1"}}\n' "$SHA_A" >"$r/as/freshness.json"
jq '. + {builder: {repo: "o/src", sha: "'"$SHA_B"'"}}' "$r/as/freshness.json" >"$r/as/lab.json"
feed_sha="$(sha256sum "$r/as/kmod-feed.tar.zst" | cut -d' ' -f1)"
mkrel() { # TAG FRESHNESS_FILE
  jq -cn --arg t "$1" --arg f "file://$r/as/$2" --arg d "file://$r/as" --arg sha "$feed_sha" --arg target "$SHA_A" '
    {tag_name: $t, draft: false, html_url: ("https://g/" + $t), target_commitish: $target, assets: [
      {name: "freshness.json", size: 1, browser_download_url: $f},
      {name: "image-report.json", size: 1, browser_download_url: ($d + "/image-report.json")},
      {name: "dev.bin", size: 1, browser_download_url: "https://g/dev.bin", digest: "sha256:aa"},
      {name: "kmod-feed.tar.zst", size: 1048576, browser_download_url: ($d + "/kmod-feed.tar.zst"), digest: ("sha256:" + $sha)}]}'
}
{ mkrel b1-main-20261201T000000Z-9 freshness.json; mkrel b1-main-20261202T000000Z-10 freshness.json
  mkrel old-main-20261202T000000Z-11 freshness.json; } >"$r/api/o_src"
mkrel b1-lab-20261203T160000Z-12 lab.json >"$r/api/o_lab"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
repo="\$(sed -E 's#^repos/([^/]+)/([^/]+)/releases.*#\\1_\\2#' <<<"\$3")"
[[ "\$repo" != o_down ]] || { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
[[ -f "$r/api/\$repo" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
cat "$r/api/\$repo"
GH
chmod +x "$r/fakebin/gh"
rels() { PATH="$r/fakebin:$PATH" "$r/scripts/pages/releases.sh" "$@"; }
if rels o/src o/lab o/gone >"$r/index.json" 2>"$r/err" && jq -e --arg a "$SHA_A" --arg b "$SHA_B" '
    (.builds | length) == 1 and (.builds[0] | .title == "Dev <1>" and .note == "trial"
      and (.channels.main | map(.tag)) == ["b1-main-20261202T000000Z-10", "b1-main-20261201T000000Z-9"]
      and .channels.main[0].builder == {repo: "o/src", sha: $a}
      and .channels.lab[0].builder == {repo: "o/src", sha: $b}
      and .channels.sealed == [] and ([.channels[][].feed.on_pages] | all))' "$r/index.json" >/dev/null; then
  ok "pages: releases of both repositories, newest first"
else ng "pages: releases of both repositories, newest first" "$(cat "$r/err" "$r/index.json")"; fi
if rels o/src o/down >/dev/null 2>&1; then ng "pages: an API failure stops"; else ok "pages: an API failure stops"; fi
if PAGES_BUDGET_MIB=3 rels o/src o/lab 2>/dev/null | jq -e '.builds[0].channels | [.main[].feed.on_pages] == [true, false] and .lab[0].feed.on_pages' >/dev/null; then
  ok "pages: over the budget the older feeds stay off the site"
else ng "pages: over the budget the older feeds stay off the site"; fi
if out="$("$r/scripts/pages/site.sh" "$r/index.json" "$r/site" https://s/x 2>&1)" \
   && [[ "$(cat "$r/site/feeds/b1-lab-20261203T160000Z-12/packages.adb")" == index ]] \
   && grep -q 'Dev &lt;1&gt;' "$r/site/index.html" && ! grep -q 'Dev <1>' "$r/site/index.html" \
   && grep -q '>2026-12-04 01:00<' "$r/site/index.html" \
   && grep -qF 'https://s/x/feeds/b1-main-20261202T000000Z-10/packages.adb kmod-' "$r/site/index.html"; then ok "pages: the site"
else ng "pages: the site" "$out"; fi
sums="$(sha256sum "$r/site/sha256sums" | cut -d' ' -f1)"
if VERIFY_TRIES=1 "$r/scripts/pages/verify.sh" "file://$r/site" "$sums" >/dev/null 2>&1; then ok "pages: verify accepts the site"
else ng "pages: verify accepts the site"; fi
printf 'x' >>"$r/site/feeds/b1-lab-20261203T160000Z-12/packages.adb"
if VERIFY_TRIES=1 "$r/scripts/pages/verify.sh" "file://$r/site" "$sums" >/dev/null 2>&1; then ng "pages: verify rejects a changed feed"
else ok "pages: verify rejects a changed feed"; fi
printf 'x' >>"$r/as/kmod-feed.tar.zst"
if "$r/scripts/pages/site.sh" "$r/index.json" "$r/site2" https://s/x >/dev/null 2>&1; then ng "pages: a feed with another hash stops"
else ok "pages: a feed with another hash stops"; fi
rm -rf "$r"

# --- the real builds compose ------------------------------------------
for b in "$SRC"/builds/*/; do
  b="$(basename "$b")"; [[ "$b" == _* ]] && continue
  if out="$("$SRC/scripts/build/compose.sh" "$b" 2>&1 >/dev/null)"; then ok "builds/$b composes"; else ng "builds/$b composes" "$out"; fi
done

echo "passed $pass, failed $fail"
((fail == 0))
