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
  'include "classify"; classify($l; $p; []; $i; $r[0] + {own_targets: ["qualcommax"]})'; }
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

# An event graded S keeps its other paths in the public report.
t="$(mktemp -d)"
echo '[{"kind":"files","repo":"o/r","ref":"m","tier":3,"pin":"a","head":"b","ahead_by":1,"class":"S","paths":[["S","libs/secret/Makefile"],["S","libs/secret/patches/1.patch"],["B","net/curl/Makefile"]]}]' >"$t/e.json"
if pub="$("$SRC/scripts/watch/report.sh" "$t/e.json" public)" && priv="$("$SRC/scripts/watch/report.sh" "$t/e.json" private)" \
   && grep -q net/curl <<<"$pub" && ! grep -q secret <<<"$pub" && grep -q ': libs/secret$' <<<"$priv"; then ok "watch: an S event keeps its other paths public"
else ng "watch: an S event keeps its other paths public" "$pub$priv"; fi
rm -rf "$t"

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
# Security commits: found by the message, in installed packages only, also when
# the package name differs from its directory (libfoo8 from package/libs/foo).
fx "repos/o/tree/compare/$SHA_A...$H1" '{"status":"ahead","ahead_by":4,"total_commits":4,"commits":[{"sha":"c1","commit":{"message":"dnsmasq: update\n\nFixes: CVE-2026-1"}},{"sha":"c2","commit":{"message":"foo: apply CVE fixes"}}],"files":[{"filename":"target/linux/x/a.c"},{"filename":"target/linux/realtek/b"},{"filename":"package/network/services/dnsmasq/Makefile"},{"filename":"package/libs/foo/Makefile"},{"filename":"package/libs/foo/patches/1.patch"},{"filename":"package/libs/bar/Makefile"},{"filename":"package/libs/baz/Makefile"},{"filename":"package/kernel/mac/Makefile"},{"filename":"target/linux/generic/kernel-7.3"}]}'
fx "repos/o/tree/compare/$SHA_A...$H1?per_page=100&page=1" '{"total_commits":4,"commits":[{"sha":"c1","commit":{"message":"dnsmasq: update\n\nFixes: CVE-2026-1"}},{"sha":"c2","commit":{"message":"foo: apply CVE fixes"}}]}'
fx "repos/o/tree/compare/$SHA_A...$H1?per_page=100&page=2" '{"total_commits":4,"commits":[{"sha":"c3","commit":{"message":"bar: fix CVE-2026-3, kernel: too"}},{"sha":"c4","commit":{"message":"baz: update"}}]}'
fx "repos/o/tree/commits/c1?per_page=100" '{"files":[{"filename":"package/network/services/dnsmasq/Makefile"}]}'
fx "repos/o/tree/commits/c2?per_page=100" '{"files":[{"filename":"package/firmware/fw/Makefile"},{"filename":"package/libs/st/Makefile"},{"filename":"package/libs/foo/patches/renamed-later.patch"},{"filename":"package/libs/foo/Makefile"},{"filename":"package/libs/foo/patches/1.patch"}]}'
fx "repos/o/tree/commits/c3?per_page=100" '{"files":[{"filename":"package/libs/bar/Makefile"},{"filename":"package/kernel/mac/Makefile"},{"filename":"target/linux/generic/kernel-7.3"},{"filename":"target/linux/realtek/b"}]}'
# shellcheck disable=SC2016  # Make variables, not shell ones
fx "repos/o/tree/contents/package/libs/foo/Makefile?ref=$H1" 'PKG_NAME:=foo
define Package/lib$(PKG_NAME)/default
define Package/lib$(PKG_NAME)
'
fx "repos/o/tree/contents/package/libs/bar/Makefile?ref=$H1" 'define Package/libbar
'
# shellcheck disable=SC2016  # Make variables, not shell ones
fx "repos/o/tree/contents/package/firmware/fw/Makefile?ref=$H1" 'define Package/fw-default
include $(INCLUDE_DIR)/package.mk
include $(wildcard ./*.mk)
'
fx "repos/o/tree/contents/package/firmware/fw?ref=$H1" '[{"type":"file","name":"ath.mk","path":"package/firmware/fw/ath.mk"},{"type":"file","name":"Makefile","path":"package/firmware/fw/Makefile"}]'
fx "repos/o/tree/contents/package/firmware/fw/ath.mk?ref=$H1" 'define Package/ath-firmware
'
# shellcheck disable=SC2016  # Make variables, not shell ones
fx "repos/o/tree/contents/package/libs/st/Makefile?ref=$H1" 'define Package/libst
define Build/InstallDev
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libst.a $(1)/usr/lib/
'
fx "repos/o/tree/contents/package/kernel/mac/Makefile?ref=$H1" 'define KernelPackage/mac80211
'
fx "repos/openwrt/packages" '{"full_name":"openwrt/packages","archived":false}'
fx "repos/openwrt/packages/commits/master" "{\"sha\":\"$SHA_B\"}"
fx "repos/up/x/pulls/7" '{"state":"closed","merged":true}'
fx "repos/openwrt/openwrt/security-advisories?per_page=100&page=1" '[{"ghsa_id":"GHSA-old","summary":"curl: x","updated_at":"2026-01-01T00:00:00Z","html_url":"https://github.com/advisories/GHSA-old"},{"ghsa_id":"GHSA-new","summary":"dnsmasq: overflow","updated_at":"2026-12-17T00:00:00Z","html_url":"https://github.com/advisories/GHSA-new"}]'
cat >"$r/fakebin/gh" <<'GH'
#!/usr/bin/env bash
[[ "$1" == api ]] && shift
path="" jqx=""
while [[ $# -gt 0 ]]; do
  case "$1" in --paginate) shift ;; -X|-H|--input) shift 2 ;; --jq) jqx="$2"; shift 2 ;; *) path="$1"; shift ;; esac
done
f="$FX/$(tr '/?&=.' '_____' <<<"$path").json"
[[ -f "$f" ]] || { echo "fake gh: no fixture for $path (HTTP 404)" >&2; exit 1; }
if [[ -n "$jqx" ]]; then jq -r "$jqx" "$f"; else cat "$f"; fi
GH
chmod +x "$r/fakebin/gh"
printf 'ath-firmware\ndnsmasq\nkmod-mac80211\nlibfoo8\n' >"$r/installed.txt"
echo '{"snapshot":{"ghsa":{"GHSA-old":"2026-01-01T00:00:00Z"}}}' >"$r/prior.json"
if out="$(FX="$r/fx" PATH="$r/fakebin:$PATH" "$r/scripts/watch/watch.sh" --out "$r/out" --state "$r/prior.json" --installed "$r/installed.txt" --tree "t1=$r/tree" 2>&1)"; then
  ev="$r/out/events.json"
  if jq -e '
      (map(select(.kind == "files"))[0] | .class == "要オーナー確認"
        and ([.paths[] | select(.[0] == "S") | .[1]] | sort) == ["package/firmware/fw/Makefile", "package/kernel/mac/Makefile", "package/libs/foo/Makefile", "package/libs/foo/patches/1.patch", "package/libs/foo/patches/renamed-later.patch", "package/libs/st/Makefile", "package/network/services/dnsmasq/Makefile", "target/linux/generic/kernel-7.3"]
        and ([.paths[] | select(.[0] != "S") | .[0]] | sort) == ["N", "R", "要オーナー確認", "要オーナー確認"])
      and (map(select(.kind == "ledger_landed") | .source) | sort) == ["a-pr", "b-patch"]
      and (map(select(.kind == "ghsa") | .source) == ["GHSA-new"])
      and (map(select(.kind == "ghsa"))[0].class == "要オーナー確認")' "$ev" >/dev/null \
     && [[ "$(tr '\n' ' ' <"$r/out/closable.txt")" == "a-pr b-patch " ]] \
     && ! grep -q 'GHSA\|libs/foo\|dnsmasq/Makefile' "$r/out/public.md" && grep -q libs/foo "$r/out/private.md" && grep -q GHSA-new "$r/out/private.md" \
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

# --- fingerprint ----------------------------------------------------------
r="$(fixture)"
d1="$("$r/scripts/build/fingerprint.sh" b1 main)"
d2="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d1" =~ ^[0-9a-f]{64}$ && "$d1" == "$d2" ]]; then ok "fingerprint: stable sha256"; else ng "fingerprint: stable sha256" "$d1 $d2"; fi
printf 'readme\n' >"$r/README.md"
mkdir -p "$r/features/unused"
printf 'x\n' >"$r/features/unused/config"
printf 'note\n' >>"$r/devices/dev/TESTING.md"
d3="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d3" == "$d1" ]]; then ok "fingerprint: documentation and unused features do not count"; else ng "fingerprint: documentation and unused features do not count" "$d1 $d3"; fi
printf 'more\n' >>"$r/features/b/config"
d4="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d4" != "$d1" ]]; then ok "fingerprint: a used feature changes the fingerprint"; else ng "fingerprint: a used feature changes the fingerprint" "$d1"; fi
mkdir -p "$r/builds/b2"
printf 'DEVICE=dev\nFEATURES=a\n' >"$r/builds/b2/build.conf"
cp "$r/builds/b1/pins-main.json" "$r/builds/b2/pins-main.json"
b2_before="$("$r/scripts/build/fingerprint.sh" b2 main)"
printf 'other\n' >>"$r/features/a/packages.txt"
d5="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d5" != "$d4" ]] && [[ "$("$r/scripts/build/fingerprint.sh" b2 main)" != "$b2_before" ]]; then
  ok "fingerprint: a shared feature changes both builds alike"
else ng "fingerprint: a shared feature changes both builds alike" "$d4 $d5"; fi
printf 'extra\n' >>"$r/builds/b2/build.conf"
d6="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d6" == "$d5" ]]; then ok "fingerprint: another build's conf does not count"; else ng "fingerprint: another build's conf does not count" "$d5 $d6"; fi
printf '{}\n' >"$r/builds/b1/pins-lab.json"
for f in affected changed plan prune; do printf '# note\n' >>"$r/scripts/build/$f.sh"; done
if [[ "$("$r/scripts/build/fingerprint.sh" b1 main)" == "$d5" ]]; then ok "fingerprint: lab pins and the scripts that only choose builds do not count"
else ng "fingerprint: lab pins and the scripts that only choose builds do not count"; fi
mkdir -p "$r/features/b/files" "$r/.github/workflows"
printf 'x\n' >"$r/features/b/files/run"
printf 'jobs:\n  # one\n  a: 1\n' >"$r/.github/workflows/build.yml"
fp() { "$r/scripts/build/fingerprint.sh" b1 main; }
was="$(fp)"
chmod +x "$r/features/b/files/run"
if [[ "$(fp)" != "$was" ]]; then ok "fingerprint: the executable bit of an overlay file counts"; else ng "fingerprint: the executable bit of an overlay file counts"; fi
was="$(fp)"
printf 'jobs:\n  # two\n  # three\n  a: 1\n' >"$r/.github/workflows/build.yml"
if [[ "$(fp)" == "$was" ]]; then ok "fingerprint: a comment in the workflow does not count"; else ng "fingerprint: a comment in the workflow does not count"; fi
printf 'jobs:\n  a: 2\n' >"$r/.github/workflows/build.yml"
if [[ "$(fp)" != "$was" ]]; then ok "fingerprint: a step of the workflow counts"; else ng "fingerprint: a step of the workflow counts"; fi
was="$(fp)"
for f in scripts/build/compose.sh scripts/build/collect.sh scripts/lib/common.sh scripts/check/config.sh scripts/check/image.sh builds/_shared/feeds.json; do
  cp "$r/$f" "$r/saved"
  if [[ "$f" == *.json ]]; then sed -i "s/$SHA_A/$SHA_B/" "$r/$f"; else printf '# note\n' >>"$r/$f"; fi
  if [[ "$(fp)" != "$was" ]]; then ok "fingerprint: $f counts"; else ng "fingerprint: $f counts"; fi
  cat "$r/saved" >"$r/$f"
done
cp "$r/scripts/lib/common.sh" "$r/scripts/lib/extra.sh"
if [[ "$(fp)" != "$was" ]]; then ok "fingerprint: another file under scripts/lib counts"; else ng "fingerprint: another file under scripts/lib counts"; fi
rm "$r/scripts/lib/extra.sh"
d6="$(fp)"
sed -i "s/$SHA_A/$SHA_B/" "$r/builds/b1/pins-main.json"
d7="$("$r/scripts/build/fingerprint.sh" b1 main)"
if [[ "$d7" != "$d6" ]]; then ok "fingerprint: changed pins change the fingerprint"; else ng "fingerprint: changed pins change the fingerprint" "$d6"; fi
rm -rf "$r"

# --- changed (daily build selection) --------------------------------------
r="$(fixture)"
mkdir -p "$r/fakebin" "$r/api"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
path=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -H|--jq|-X) shift 2 ;;
    --paginate|--slurp) shift ;;
    *) path="\$1"; shift ;;
  esac
done
case "\$path" in
  "repos/o/r/releases?per_page=100") cat "$r/api/releases-pages.json" ;;
  repos/o/r/releases/assets/*) id="\${path##*/}"; cat "$r/api/asset-\$id.json" ;;
  *) echo "fake gh: no fixture for \$path" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
changed_out() { GITHUB_REPOSITORY=o/r FX="$r/api" PATH="$r/fakebin:$PATH" "$r/scripts/build/changed.sh" 2>"$r/err"; }
rel() { jq -cn --arg tag "$1" --argjson assets "$2" '{draft:false,tag_name:$tag,assets:$assets}'; }
local_d="$("$r/scripts/build/fingerprint.sh" b1 main)"
asset_json() { jq -cn --arg d "$1" '{build:"b1",channel:"main",version:1,digest:$d}'; }
printf '[[]]\n' >"$r/api/releases-pages.json"
if [[ "$(changed_out)" == 'builds=["b1"]' ]]; then ok "changed: no release yet builds everything"; else ng "changed: no release yet builds everything" "$(cat "$r/err")"; fi
printf '[[%s]]\n' "$(rel b1-main-20261201T000000Z-9 '[{"name":"build-inputs.json","id":11}]')" >"$r/api/releases-pages.json"
asset_json "$local_d" >"$r/api/asset-11.json"
if [[ "$(changed_out)" == 'builds=[]' ]]; then ok "changed: same fingerprint skips the build"; else ng "changed: same fingerprint skips the build" "$(cat "$r/err")"; fi
asset_json "$SHA_B" >"$r/api/asset-11.json"
if [[ "$(changed_out)" == 'builds=["b1"]' ]]; then ok "changed: another fingerprint builds"; else ng "changed: another fingerprint builds" "$(cat "$r/err")"; fi
printf '[[%s]]\n' "$(rel b1-main-20261201T000000Z-9 '[]')" >"$r/api/releases-pages.json"
if [[ "$(changed_out)" == 'builds=["b1"]' ]]; then ok "changed: a release without build-inputs.json builds"; else ng "changed: a release without build-inputs.json builds" "$(cat "$r/err")"; fi
asset_json "$SHA_B" >"$r/api/asset-12.json"
asset_json "$local_d" >"$r/api/asset-11.json"
printf '[[%s,%s]]\n' \
  "$(rel b1-main-20261101T000000Z-8 '[{"name":"build-inputs.json","id":12}]')" \
  "$(rel b1-main-20261201T000000Z-9 '[{"name":"build-inputs.json","id":11}]')" >"$r/api/releases-pages.json"
if [[ "$(changed_out)" == 'builds=[]' ]]; then ok "changed: compares with the newest main release"; else ng "changed: compares with the newest main release" "$(cat "$r/err")"; fi
printf '[[%s],[%s]]\n' \
  "$(rel b1-main-20261101T000000Z-8 '[{"name":"build-inputs.json","id":12}]')" \
  "$(rel b1-main-20261201T000000Z-9 '[{"name":"build-inputs.json","id":11}]')" >"$r/api/releases-pages.json"
if [[ "$(changed_out)" == 'builds=[]' ]]; then ok "changed: reads every page of the releases"; else ng "changed: reads every page of the releases" "$(cat "$r/err")"; fi
printf '<html>\n' >"$r/api/asset-11.json"
if [[ "$(changed_out)" == 'builds=["b1"]' ]]; then ok "changed: an unreadable build-inputs.json builds"; else ng "changed: an unreadable build-inputs.json builds" "$(cat "$r/err")"; fi
rm "$r/api/asset-11.json"
if changed_out >/dev/null; then ng "changed: a failed download stops"; else ok "changed: a failed download stops"; fi
rm -f "$r/api/releases-pages.json"
if changed_out >/dev/null; then ng "changed: an API failure stops"; else ok "changed: an API failure stops"; fi
rm -rf "$r"

# --- prune: main keeps the releases still young enough to be promoted -----
r="$(fixture)"
mkdir -p "$r/fakebin"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
method=GET path="" jqx=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -X) method="\$2"; shift 2 ;;
    --jq) jqx="\$2"; shift 2 ;;
    --paginate) shift ;;
    *) path="\$1"; shift ;;
  esac
done
if [[ "\$method" == DELETE ]]; then printf '%s\n' "\$path" >>"$r/deleted.txt"; exit 0; fi
case "\$path" in
  "repos/o/r/releases?per_page=100")
    if [[ -n "\$jqx" ]]; then jq -r "\$jqx" "$r/releases.json"; else cat "$r/releases.json"; fi ;;
  *) echo "fake gh: no fixture for \$path" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
NOW=2000000000
stamp_of() { date -u -d "@$1" +%Y%m%dT%H%M%SZ; }
rels='[]'
id=100
for age in 1 2 3 5 6 7 9 10; do
  ep=$((NOW - age * 86400))
  rels="$(jq -c --arg t "b1-main-$(stamp_of "$ep")-$id" --argjson id "$id" '. + [{tag_name:$t,id:$id,draft:false}]' <<<"$rels")"
  id=$((id + 1))
done
printf '%s\n' "$rels" >"$r/releases.json"
prune_run() { : >"$r/deleted.txt"; NOW_EPOCH=$NOW GITHUB_REPOSITORY=o/r PATH="$r/fakebin:$PATH" "$r/scripts/build/prune.sh" "$@" 2>"$r/err"; }
prune_run --retain-days 8 b1-main- 3
if [[ "$(grep -c '^repos/o/r/releases/' "$r/deleted.txt")" == 2 ]] && grep -q '/releases/106' "$r/deleted.txt" && grep -q '/releases/107' "$r/deleted.txt" \
   && ! grep -q '/releases/100' "$r/deleted.txt" && ! grep -q '/releases/105' "$r/deleted.txt"; then
  ok "prune: retain-days keeps the newest 3 and everything younger than 8 days"
else ng "prune: retain-days keeps the newest 3 and everything younger than 8 days" "$(cat "$r/deleted.txt" "$r/err")"; fi
prune_run b1-main- 3
if [[ "$(grep -c '^repos/o/r/releases/' "$r/deleted.txt")" == 5 ]] && ! grep -q '/releases/102' "$r/deleted.txt" && grep -q '/releases/103' "$r/deleted.txt"; then
  ok "prune: without retain-days only the newest 3 stay"
else ng "prune: without retain-days only the newest 3 stay" "$(cat "$r/deleted.txt" "$r/err")"; fi
rm -rf "$r"

# --- candidate (sealed promotion decision) --------------------------------
r="$(fixture)"
mkdir -p "$r/fakebin" "$r/api"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
path=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --paginate|--slurp) shift ;;
    *) path="\$1"; shift ;;
  esac
done
case "\$path" in
  "repos/o/r/releases?per_page=100") cat "$r/api/releases-pages.json" ;;
  "repos/o/r/issues?state=all&per_page=100") cat "$r/api/issues-pages.json" ;;
  *) echo "fake gh: no fixture for \$path" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
NOW=1800000000
iso_of() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
stamp_of() { date -u -d "@$1" +%Y%m%dT%H%M%SZ; }
cand_rel() { # EPOCH RUN ASSETS_JSON [BUILD]
  jq -cn --arg tag "${4:-b1}-main-$(stamp_of "$1")-$2" --arg pub "$(iso_of "$1")" --argjson assets "$3" \
    '{draft:false,tag_name:$tag,published_at:$pub,assets:$assets}'; }
cand_issue() { # EPOCH PR_OR_NULL LABELS_JSON USER_LOGIN STATE NUMBER
  jq -cn --arg at "$(iso_of "$1")" --argjson pr "${2:-null}" --argjson labels "${3:-[]}" \
    --arg user "${4:-someone}" --arg state "${5:-open}" --argjson num "${6:-1}" \
    '{number:$num, state:$state, created_at:$at, labels:$labels, user:{login:$user}} + (if $pr == null then {} else {pull_request:{}} end)'; }
good_assets='[{"name":"freshness.json"},{"name":"image-report.json"},{"name":"sha256sums"},{"name":"build-inputs.json"}]'
set_cand() { printf '[[%s]]\n' "$1" >"$r/api/releases-pages.json"; printf '[[%s]]\n' "${2:-}" >"$r/api/issues-pages.json"; }
cand() { NOW_EPOCH=$NOW LAG_DAYS=7 PATH="$r/fakebin:$PATH" "$r/scripts/release/candidate.sh" o/r b1; }
cand_b2() { NOW_EPOCH=$NOW LAG_DAYS=7 PATH="$r/fakebin:$PATH" "$r/scripts/release/candidate.sh" o/r b2; }
set_cand ""
out="$(cand)"
if jq -e '.status == "none"' <<<"$out" >/dev/null; then ok "candidate: nothing old enough"; else ng "candidate: nothing old enough" "$out"; fi
set_cand "$(cand_rel $((NOW - 3 * 86400)) 20 "$good_assets")" ""
out="$(cand)"
if jq -e '.status == "none"' <<<"$out" >/dev/null; then ok "candidate: younger than 7 days is not promoted"; else ng "candidate: younger than 7 days is not promoted" "$out"; fi
set_cand "$(cand_rel $((NOW - 10 * 86400)) 19 "$good_assets"),$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" ""
out="$(cand)"
if jq -e --arg t "b1-main-$(stamp_of $((NOW - 8 * 86400)))-20" --arg s "b1-sealed-$(stamp_of $((NOW - 8 * 86400)))-20" '.status == "promote" and .main_tag == $t and .sealed_tag == $s' <<<"$out" >/dev/null; then
  ok "candidate: promotes the newest main release that is 7 days old"
else ng "candidate: promotes the newest main release that is 7 days old" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 2 * 86400)) null '[]' someone open 11)"
out="$(cand)"
if jq -e '.status == "blocked" and (.reason | contains("open Issue #11"))' <<<"$out" >/dev/null; then ok "candidate: an open Issue filed during the lag blocks"; else ng "candidate: an open Issue filed during the lag blocks" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 20 * 86400)) null '[]' someone open 7)"
out="$(cand)"
if jq -e '.status == "blocked" and (.reason | contains("open Issue #7"))' <<<"$out" >/dev/null; then ok "candidate: an open Issue older than the candidate blocks"; else ng "candidate: an open Issue older than the candidate blocks" "$out"; fi
set_cand "$(cand_rel $((NOW - 10 * 86400)) 19 "$good_assets"),$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 9 * 86400)) null '[]' someone open 8)"
out="$(cand)"
if jq -e --arg t "b1-main-$(stamp_of $((NOW - 8 * 86400)))-20" '.status == "blocked" and .main_tag == $t and (.reason | contains("open Issue #8"))' <<<"$out" >/dev/null; then
  ok "candidate: an open Issue blocks a release made after it too"
else ng "candidate: an open Issue blocks a release made after it too" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets"),$(cand_rel $((NOW - 8 * 86400)) 21 "$good_assets" b2)" "$(cand_issue $((NOW - 9 * 86400)) null '[]' someone open 9)"
out="$(cand_b2)"
if jq -e --arg t "b2-main-$(stamp_of $((NOW - 8 * 86400)))-21" '.status == "blocked" and .main_tag == $t and (.reason | contains("open Issue #9"))' <<<"$out" >/dev/null; then
  ok "candidate: an open Issue blocks another build too"
else ng "candidate: an open Issue blocks another build too" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 9 * 86400)) null '[]' someone closed 10)"
out="$(cand)"
if jq -e '.status == "promote"' <<<"$out" >/dev/null; then ok "candidate: closing an older Issue clears the block"; else ng "candidate: closing an older Issue clears the block" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 9 * 86400)) null '[{"name":"enhancement"}]' someone open 12)"
out="$(cand)"
if jq -e '.status == "promote"' <<<"$out" >/dev/null; then ok "candidate: an open enhancement Issue does not block"; else ng "candidate: an open enhancement Issue does not block" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 9 * 86400)) null '[{"name":"question"}]' someone open 13)"
out="$(cand)"
if jq -e '.status == "promote"' <<<"$out" >/dev/null; then ok "candidate: an open question Issue does not block"; else ng "candidate: an open question Issue does not block" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 2 * 86400)) 1)"
out="$(cand)"
if jq -e '.status == "promote"' <<<"$out" >/dev/null; then ok "candidate: a pull request does not count"; else ng "candidate: a pull request does not count" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 2 * 86400)) null '[{"name":"bug"}]' someone open 14)"
out="$(cand)"
if jq -e '.status == "blocked" and (.reason | contains("open Issue #14"))' <<<"$out" >/dev/null; then ok "candidate: a labeled Issue still blocks"; else ng "candidate: a labeled Issue still blocks" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 2 * 86400)) null '[]' 'github-actions[bot]' open 15)"
out="$(cand)"
if jq -e '.status == "promote"' <<<"$out" >/dev/null; then ok "candidate: an Issue opened by the watch does not block"; else ng "candidate: an Issue opened by the watch does not block" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 2 * 86400)) null '[]' someone closed 16)"
out="$(cand)"
if jq -e '.status == "blocked" and (.reason | contains("after this main release (#16)"))' <<<"$out" >/dev/null; then ok "candidate: an Issue closed since still blocks that release"; else ng "candidate: an Issue closed since still blocks that release" "$out"; fi
printf '[[%s],[%s]]\n' "$(cand_rel $((NOW - 3 * 86400)) 21 "$good_assets")" "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" >"$r/api/releases-pages.json"
printf '[[],[%s]]\n' "$(cand_issue $((NOW - 2 * 86400)) null '[]' someone open 17)" >"$r/api/issues-pages.json"
out="$(cand)"
if jq -e '.status == "blocked" and (.reason | contains("open Issue #17"))' <<<"$out" >/dev/null; then ok "candidate: reads every page of releases and Issues"; else ng "candidate: reads every page of releases and Issues" "$out"; fi
# A closed bug between the two releases blocks the older but not the newer.
set_cand "$(cand_rel $((NOW - 10 * 86400)) 19 "$good_assets"),$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets")" "$(cand_issue $((NOW - 9 * 86400)) null '[]' someone closed 18)"
out="$(cand)"
if jq -e --arg t "b1-main-$(stamp_of $((NOW - 8 * 86400)))-20" '.status == "promote" and .main_tag == $t' <<<"$out" >/dev/null; then
  ok "candidate: a main release made after the bug passes"
else ng "candidate: a main release made after the bug passes" "$out"; fi
set_cand "$(cand_rel $((NOW - 8 * 86400)) 20 "$good_assets"),$(jq -cn --arg tag "b1-sealed-$(stamp_of $((NOW - 8 * 86400)))-20" '{draft:false,tag_name:$tag,published_at:"2026-01-01T00:00:00Z",assets:[]}')" ""
out="$(cand)"
if jq -e '.status == "done"' <<<"$out" >/dev/null; then ok "candidate: an already promoted release is done"; else ng "candidate: an already promoted release is done" "$out"; fi
set_cand "$(cand_rel $((NOW - 9 * 86400)) 18 '[{"name":"freshness.json"}]'),$(cand_rel $((NOW - 10 * 86400)) 17 "$good_assets")" ""
out="$(cand)"
if jq -e --arg t "b1-main-$(stamp_of $((NOW - 10 * 86400)))-17" '.status == "promote" and .main_tag == $t' <<<"$out" >/dev/null; then
  ok "candidate: a release without its checksums is skipped"
else ng "candidate: a release without its checksums is skipped" "$out"; fi
set_cand "$(cand_rel $((NOW - 9 * 86400)) 18 '[{"name":"freshness.json"},{"name":"image-report.json"},{"name":"sha256sums"}]'),$(cand_rel $((NOW - 10 * 86400)) 17 "$good_assets")" ""
out="$(cand)"
if jq -e --arg t "b1-main-$(stamp_of $((NOW - 10 * 86400)))-17" '.status == "promote" and .main_tag == $t' <<<"$out" >/dev/null; then
  ok "candidate: a release without build-inputs.json is skipped"
else ng "candidate: a release without build-inputs.json is skipped" "$out"; fi
rm -rf "$r"

# --- promote (copy main assets to sealed) ---------------------------------
r="$(fixture)"
mkdir -p "$r/fakebin" "$r/fx"
NOW=1800000000
main_epoch=$((NOW - 8 * 86400))
main_stamp="$(date -u -d "@$main_epoch" +%Y%m%dT%H%M%SZ)"
main_tag="b1-main-$main_stamp-20"
sealed_tag="b1-sealed-$main_stamp-20"
mkdir -p "$r/fx/assets-$main_tag"
printf 'image\n' >"$r/fx/assets-$main_tag/image.bin"
printf '{"within_limit":true}\n' >"$r/fx/assets-$main_tag/image-report.json"
printf '{"versions":{"kernel":"1"}}\n' >"$r/fx/assets-$main_tag/freshness.json"
(cd "$r/fx/assets-$main_tag" && sha256sum image.bin image-report.json freshness.json >sha256sums)
jq -n --arg tag "$main_tag" '{draft:false,tag_name:$tag,published_at:"2026-01-01T00:00:00Z",assets:[{name:"freshness.json"},{name:"image-report.json"},{name:"sha256sums"},{name:"build-inputs.json"}]}' >"$r/fx/rel.json"
jq -n --arg tag "$main_tag" '{body:"## b1(main)\n\n- kernel 1\n",target_commitish:"targetsha"}' >"$r/fx/release-$main_tag.json"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
cmd="\$1"; shift
case "\$cmd" in
  api)
    path="" jqx=""
    while [[ \$# -gt 0 ]]; do
      case "\$1" in
        -H) shift 2 ;;
        --paginate|--slurp) shift ;;
        --jq) jqx="\$2"; shift 2 ;;
        *) path="\$1"; shift ;;
      esac
    done
    case "\$path" in
      "repos/o/r/releases?per_page=100")
        if [[ -n "\$jqx" ]]; then jq -r "\$jqx" <<<"\$(jq -c '.[0]' "$r/fx/releases-pages.json")"; else cat "$r/fx/releases-pages.json"; fi ;;
      "repos/o/r/issues?state=all&per_page=100") printf '[[]]\n' ;;
      repos/o/r/releases/tags/*) cat "$r/fx/release-\${path##*/}.json" ;;
      *) echo "fake gh api: \$path" >&2; exit 1 ;;
    esac ;;
  release)
    sub="\$1"; shift
    case "\$sub" in
      download)
        tag="\$1"; shift; dir=""
        while [[ \$# -gt 0 ]]; do case "\$1" in --repo|-R) shift 2 ;; --dir|-D) dir="\$2"; shift 2 ;; *) shift ;; esac; done
        cp -a "$r/fx/assets-\$tag/." "\$dir/" ;;
      create)
        printf '%s\n' "\$*" >"$r/fx/created.args"
        tag="\$1"
        printf '%s\n' "\$tag" >"$r/fx/created.tag"
        while [[ \$# -gt 0 ]]; do if [[ "\$1" == --notes-file ]]; then cp "\$2" "$r/fx/created.notes"; fi; shift; done ;;
      delete) exit 0 ;;
      *) echo "fake gh release: \$sub" >&2; exit 1 ;;
    esac ;;
  *) echo "fake gh: \$cmd" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
printf '[[%s]]\n' "$(cat "$r/fx/rel.json")" >"$r/fx/releases-pages.json"
promote_run() { GITHUB_REPOSITORY=o/r NOW_EPOCH=$NOW LAG_DAYS=7 PATH="$r/fakebin:$PATH" "$r/scripts/release/promote.sh" b1 2>"$r/err"; }
if promote_run && [[ "$(cat "$r/fx/created.tag")" == "$sealed_tag" ]] \
   && grep -q -- "--target targetsha" "$r/fx/created.args" && grep -q 'image.bin' "$r/fx/created.args" \
   && grep -q 'sha256sums' "$r/fx/created.args" && ! grep -q -- '--prerelease' "$r/fx/created.args" \
   && [[ "$(head -n1 "$r/fx/created.notes")" == "## b1(sealed)" ]] && grep -q 'kernel 1' "$r/fx/created.notes"; then
  ok "promote: copies the main assets into a sealed release"
else ng "promote: copies the main assets into a sealed release" "$(cat "$r/fx/created.args" "$r/fx/created.notes" "$r/err" 2>/dev/null)"; fi
jq '.body = "## b1\n\n- kernel 1\n"' "$r/fx/release-$main_tag.json" >"$r/fx/old.json" && mv "$r/fx/old.json" "$r/fx/release-$main_tag.json"
if promote_run && [[ "$(head -n1 "$r/fx/created.notes")" == "## b1(sealed)" ]]; then ok "promote: a heading without a channel gets one too"
else ng "promote: a heading without a channel gets one too" "$(cat "$r/fx/created.notes" "$r/err")"; fi
printf 'broken\n' >>"$r/fx/assets-$main_tag/image.bin"
rm -f "$r/fx/created.tag" "$r/fx/created.args"
if promote_run; then ng "promote: a bad checksum stops before publishing"; else ok "promote: a bad checksum stops before publishing"; fi
if [[ ! -e "$r/fx/created.tag" ]]; then ok "promote: no release is created after a bad checksum"; else ng "promote: no release is created after a bad checksum"; fi
# b1 is still broken; b2 comes after it and is fine.
cp -R "$r/builds/b1" "$r/builds/b2"
other="${main_tag/#b1/b2}"
mkdir -p "$r/fx/assets-$other"
printf 'ok\n' >"$r/fx/assets-$other/image.bin"
(cd "$r/fx/assets-$other" && sha256sum image.bin >sha256sums)
cp "$r/fx/release-$main_tag.json" "$r/fx/release-$other.json"
jq -c --arg t "$other" '[[., (. + {tag_name: $t})]]' "$r/fx/rel.json" >"$r/fx/releases-pages.json"
if GITHUB_REPOSITORY=o/r NOW_EPOCH=$NOW PATH="$r/fakebin:$PATH" "$r/scripts/release/promote.sh" 2>"$r/err"; then ng "promote: one failed build fails the run"
elif grep -q 'not promoted: b1$' "$r/err"; then ok "promote: one failed build fails the run"
else ng "promote: one failed build fails the run" "$(cat "$r/err")"; fi
if [[ "$(cat "$r/fx/created.tag" 2>/dev/null)" == "${sealed_tag/#b1/b2}" ]]; then ok "promote: the builds after a failed one are still promoted"
else ng "promote: the builds after a failed one are still promoted" "$(cat "$r/err")"; fi
# A build whose candidate decision fails does not hold back the others.
mv "$r/scripts/release/candidate.sh" "$r/scripts/release/candidate.real"
cat >"$r/scripts/release/candidate.sh" <<SH
#!/usr/bin/env bash
[[ "\$2" == b1 ]] && { echo "candidate failed" >&2; exit 1; }
exec "$r/scripts/release/candidate.real" "\$@"
SH
chmod +x "$r/scripts/release/candidate.sh"
rm -f "$r/fx/created.tag" "$r/fx/created.args"
if GITHUB_REPOSITORY=o/r NOW_EPOCH=$NOW PATH="$r/fakebin:$PATH" "$r/scripts/release/promote.sh" 2>"$r/err"; then ng "promote: a candidate failure fails the run at the end"
elif grep -q 'not promoted: b1$' "$r/err"; then ok "promote: a candidate failure fails the run at the end"
else ng "promote: a candidate failure fails the run at the end" "$(cat "$r/err")"; fi
if [[ "$(cat "$r/fx/created.tag" 2>/dev/null)" == "${sealed_tag/#b1/b2}" ]]; then ok "promote: a candidate failure does not hold back the other builds"
else ng "promote: a candidate failure does not hold back the other builds" "$(cat "$r/err")"; fi
mv "$r/scripts/release/candidate.real" "$r/scripts/release/candidate.sh"
# A build whose prune fails does not hold back the others.
printf 'image\n' >"$r/fx/assets-$main_tag/image.bin"
(cd "$r/fx/assets-$main_tag" && sha256sum image.bin image-report.json freshness.json >sha256sums)
mv "$r/scripts/build/prune.sh" "$r/scripts/build/prune.real"
cat >"$r/scripts/build/prune.sh" <<SH
#!/usr/bin/env bash
[[ "\$1" == b1-sealed-* ]] && { echo "prune failed" >&2; exit 1; }
exec "$r/scripts/build/prune.real" "\$@"
SH
chmod +x "$r/scripts/build/prune.sh"
rm -f "$r/fx/created.tag" "$r/fx/created.args"
if GITHUB_REPOSITORY=o/r NOW_EPOCH=$NOW PATH="$r/fakebin:$PATH" "$r/scripts/release/promote.sh" 2>"$r/err"; then ng "promote: a prune failure fails the run at the end"
elif grep -q 'not promoted: b1$' "$r/err"; then ok "promote: a prune failure fails the run at the end"
else ng "promote: a prune failure fails the run at the end" "$(cat "$r/err")"; fi
if [[ "$(cat "$r/fx/created.tag" 2>/dev/null)" == "${sealed_tag/#b1/b2}" ]]; then ok "promote: a prune failure does not hold back the other builds"
else ng "promote: a prune failure does not hold back the other builds" "$(cat "$r/err")"; fi
mv "$r/scripts/build/prune.real" "$r/scripts/build/prune.sh"
rm -rf "$r"

# --- affected (pull request builds) ---------------------------------------
r="$(fixture)"
mkdir -p "$r/builds/b2"
printf 'DEVICE=dev\nFEATURES=a\n' >"$r/builds/b2/build.conf"
jq 'del(.shared)' "$r/builds/b1/pins-main.json" >"$r/builds/b2/pins-main.json"
git -C "$r" init -q
git -C "$r" config user.email t@example.com
git -C "$r" config user.name t
git -C "$r" add -A
git -C "$r" commit -qm base
prev="$(git -C "$r" rev-parse HEAD)"
aff_check() { # PATH WANT LABEL
  local p="$1" want="$2" label="$3" got
  mkdir -p "$r/$(dirname "$p")"
  printf '# change\n' >>"$r/$p"
  git -C "$r" add -A
  git -C "$r" commit -qm "change $p"
  got="$(PATH="$PATH" "$r/scripts/build/affected.sh" "$prev" "$(git -C "$r" rev-parse HEAD)" main)"
  prev="$(git -C "$r" rev-parse HEAD)"
  if [[ "$got" == "builds=$want" ]]; then ok "affected: $label"; else ng "affected: $label" "$got"; fi
}
aff_check features/b/config '["b1"]' "a feature reaches only the builds that use it"
aff_check features/a/packages.txt '["b1","b2"]' "a shared feature reaches both builds"
aff_check devices/dev/config '["b1","b2"]' "a device reaches every build of the device"
aff_check devices/dev/TESTING.md '[]' "TESTING.md reaches no build"
aff_check builds/b1/build.conf '["b1"]' "a build conf reaches only that build"
aff_check builds/_shared/feeds.json '["b1"]' "a shared feed reaches the builds that include it"
aff_check scripts/build/compose.sh '["b1","b2"]' "a build script reaches every build"
aff_check scripts/lib/common.sh '["b1","b2"]' "the common library reaches every build"
aff_check scripts/check/config.sh '["b1","b2"]' "the config check reaches every build"
aff_check scripts/check/image.sh '["b1","b2"]' "the image check reaches every build"
aff_check .github/workflows/build.yml '["b1","b2"]' "the build workflow reaches every build"
aff_check builds/b1/pins-main.json '["b1"]' "the main pins reach that build"
aff_check builds/b1/pins-lab.json '[]' "the lab pins reach no main build"
aff_check scripts/build/prune.sh '[]' "a script that only tidies releases reaches no build"
aff_check README.md '[]' "README reaches no build"
aff_check scripts/watch/watch.sh '[]' "the watch reaches no build"
aff_check ledger/ledger.yaml '[]' "the ledger reaches no build"
rm -rf "$r"

# --- merge (pull requests) ------------------------------------------------
# A fake gh over one pull request: "refuse" makes GitHub turn the update of
# the branch down, and a moved branch marks the pull request as merged.
r="$(fixture)"
mkdir -p "$r/fakebin"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$r/calls"
case "\$*" in
  "api repos/o/r/pulls/7") cat "$r/pr.json" ;;
  "api -X PATCH repos/o/r/git/refs/heads/main "*)
    [[ ! -f "$r/refuse" ]] || { echo "Update is not a fast forward (HTTP 422)" >&2; exit 1; }
    jq '.merged = true | .state = "closed"' "$r/pr.json" >"$r/pr.new" && mv "$r/pr.new" "$r/pr.json" ;;
  "api -X DELETE repos/o/r/git/refs/heads/topic/x") ;;
  *) echo "fake gh: \$*" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
merge_pr() { # JQ_CHANGE: run merge.sh on the pull request with this change
  jq -n --arg h "$SHA_A" '{state: "open", draft: false, merged: false,
    head: {sha: $h, ref: "topic/x", repo: {full_name: "o/r"}},
    base: {ref: "main", repo: {full_name: "o/r"}}}' | jq "$1" >"$r/pr.json"
  : >"$r/calls"
  MERGE_WAIT=0 PATH="$r/fakebin:$PATH" "$r/scripts/pr/merge.sh" o/r 7 "$SHA_A" 2>"$r/err"
}
if [[ "$(merge_pr .)" == merged=true ]] && grep -qx "api -X PATCH repos/o/r/git/refs/heads/main -f sha=$SHA_A -F force=false" "$r/calls" \
   && [[ "$(tail -n1 "$r/calls")" == "api -X DELETE repos/o/r/git/refs/heads/topic/x" ]]; then ok "merge: moves main to the tested commit, then deletes the branch"
else ng "merge: moves main to the tested commit, then deletes the branch" "$(cat "$r/calls" "$r/err")"; fi
for change in '.head.sha = "new"' '.draft = true' '.state = "closed"' \
  '.base.ref = "dev"' '.base.repo.full_name = "other/r"' '.head.repo.full_name = "other/r"'; do
  if [[ "$(merge_pr "$change")" == merged=false ]] && ! grep -q -- '-X' "$r/calls"; then ok "merge: nothing happens with $change"
  else ng "merge: nothing happens with $change" "$(cat "$r/calls" "$r/err")"; fi
done
touch "$r/refuse"
if out="$(merge_pr .)"; then ng "merge: fails when main has moved on" "$out"
elif [[ -z "$out" ]] && ! grep -q DELETE "$r/calls"; then ok "merge: fails when main has moved on"
else ng "merge: fails when main has moved on" "$out"; fi
rm -rf "$r"

# --- resolve (dispatched pull requests) -----------------------------------
r="$(fixture)"
mkdir -p "$r/fakebin"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
path="\$1"
case "\$path" in
  "repos/o/r/pulls/7") cat "$r/pr.json" ;;
  *) echo "fake gh: \$path" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
resolve_pr() { # JQ_CHANGE
  jq -n --arg h "$SHA_A" --arg b "$SHA_B" '
    {state: "open", draft: false,
     head: {sha: $h, ref: "topic/x", repo: {full_name: "o/r"}},
     base: {sha: $b, ref: "main", repo: {full_name: "o/r"}}}' | jq "$1" >"$r/pr.json"
  PATH="$r/fakebin:$PATH" "$r/scripts/pr/resolve.sh" o/r 7 2>"$r/err"
}
if out="$(resolve_pr .)" && [[ "$out" == "number=7"$'\n'"head=$SHA_A"$'\n'"head_ref=topic/x"$'\n'"base=$SHA_B" ]]; then
  ok "resolve: an open same-repository pull request to main is accepted"
else ng "resolve: an open same-repository pull request to main is accepted" "$out $(cat "$r/err")"; fi
for change in '.state = "closed"' '.draft = true' '.head.repo.full_name = "other/r"' \
  '.base.repo.full_name = "other/r"' '.base.ref = "dev"' '.head.sha = "main"'; do
  if out="$(resolve_pr "$change")"; then ng "resolve: rejects $change" "$out"
  else ok "resolve: rejects $change"; fi
done
if out="$(PATH="$r/fakebin:$PATH" "$r/scripts/pr/resolve.sh" o/r nope 2>"$r/err")"; then
  ng "resolve: rejects a non-numeric pull request number" "$out"
else ok "resolve: rejects a non-numeric pull request number"; fi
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

# --- update-pins (watch opens or updates a PR for upstream pin updates) ---
r="$(fixture)"
SHA_C=3333333333333333333333333333333333333333
SHA_D=4444444444444444444444444444444444444444
SHA_E=5555555555555555555555555555555555555555
SHA_F=6666666666666666666666666666666666666666
mkdir -p "$r/fakebin" "$r/fx" "$r/builds/b2"
cat >"$r/builds/_shared/feeds.json" <<EOF
{
  "feeds": [
    {"name": "f1", "repo": "https://github.com/o/f1.git", "ref": "m", "sha": "$SHA_A"}
  ]
}
EOF
cat >"$r/builds/b1/pins-main.json" <<EOF
{
  "tree": {"name": "t1", "repo": "https://github.com/o/t1.git", "ref": "m", "sha": "$SHA_A"},
  "shared": ["_shared/feeds.json"],
  "feeds": [
    {"name": "f2", "repo": "https://github.com/o/f2.git", "ref": "m", "sha": "$SHA_B"}
  ]
}
EOF
printf 'DEVICE=dev\nFEATURES=a\n' >"$r/builds/b2/build.conf"
cat >"$r/builds/b2/pins-main.json" <<EOF
{
  "tree": {"name": "t1", "repo": "https://github.com/o/t1.git", "ref": "m", "sha": "$SHA_A"},
  "shared": ["_shared/feeds.json"],
  "feeds": [
    {"name": "f1", "repo": "https://github.com/fork/f1.git", "ref": "x", "sha": "$SHA_B"},
    {"name": "f3", "repo": "https://github.com/o/f3.git", "ref": "m", "sha": "$SHA_B"}
  ]
}
EOF
printf '[[]]\n' >"$r/fx/pulls-pages.json"
printf '42\n' >"$r/fx/new-pr-number"
tip() { printf '%s\n' "$3" >"$r/fx/tip-$1-$2.sha"; }
tip o_t1 m "$SHA_C"
tip o_f1 m "$SHA_D"
tip o_f2 m "$SHA_E"
tip fork_f1 x "$SHA_E"
tip o_f3 m "$SHA_B"
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
method=GET path="" jqx="" input=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --paginate|--slurp) shift ;;
    --jq) jqx="\$2"; shift 2 ;;
    --input) input="\$2"; shift 2 ;;
    -X) method="\$2"; shift 2 ;;
    -H) shift 2 ;;
    *) path="\$1"; shift ;;
  esac
done
printf '%s %s\n' "\$method" "\$path" >>"$r/gh-calls"
case "\$method \$path" in
  "GET repos/o/r/pulls?state=open&per_page=100") cat "$r/fx/pulls-pages.json" ;;
  "POST repos/o/r/pulls")
    [[ "\$input" == "-" ]] || { echo "fake gh: no input for pull request" >&2; exit 1; }
    cat >"$r/fx/pr-request.json"
    if [[ -n "\$jqx" ]]; then jq -r "\$jqx" <<<"{\"number\": \$(cat "$r/fx/new-pr-number")}"; else printf '{"number": %s}\n' "\$(cat "$r/fx/new-pr-number")"; fi ;;
  "PATCH repos/o/r/pulls/"*)
    [[ "\$input" == "-" ]] || { echo "fake gh: no input for pull request patch" >&2; exit 1; }
    cat >"$r/fx/pr-patch.json"
    printf '{}\n' ;;
  "GET repos/"*/commits/*)
    printf '%s\n' "\$path" >>"$r/commit-calls"
    rest="\${path#repos/}"; slug="\${rest%/commits/*}"; ref="\${rest##*/commits/}"
    f="$r/fx/tip-\$(tr '/' '_' <<<"\$slug")-\$(tr '/' '_' <<<"\$ref").sha"
    [[ -f "\$f" ]] || { echo "fake gh: no tip for \$path" >&2; exit 1; }
    if [[ -n "\$jqx" ]]; then jq -r "\$jqx" <<<"{\"sha\": \"\$(cat "\$f")\"}"; else printf '{"sha": "%s"}\n' "\$(cat "\$f")"; fi ;;
  *) echo "fake gh: \$method \$path" >&2; exit 1 ;;
esac
GH
chmod +x "$r/fakebin/gh"
git -C "$r" init -q -b main
git -C "$r" config user.email t@example.com
git -C "$r" config user.name t
git -C "$r" add -A
git -C "$r" commit -qm base
git init -q --bare "$r/remote.git"
git -C "$r" remote add origin "$r/remote.git"
git -C "$r" push -q -u origin main
pins_run() {
  COMMIT_NAME="Test Committer" COMMIT_EMAIL="test@example.com" GITHUB_REPOSITORY=o/r \
    PATH="$r/fakebin:$PATH" "$r/scripts/watch/update-pins.sh" 2>"$r/err"
}
: >"$r/commit-calls"
: >"$r/gh-calls"
if out="$(pins_run)" && [[ "$out" == "pr=42" ]] \
   && jq -e '.head == "watch/pins" and .base == "main" and (.draft // false) == false
              and (.body | contains("builds/_shared/feeds.json"))' "$r/fx/pr-request.json" >/dev/null \
   && jq -e --arg d "$SHA_D" '.feeds[0].sha == $d' <<<"$(git -C "$r" show watch/pins:builds/_shared/feeds.json)" >/dev/null \
   && jq -e --arg c "$SHA_C" --arg e "$SHA_E" '.tree.sha == $c and (.feeds[] | select(.name == "f2") | .sha) == $e' \
        <<<"$(git -C "$r" show watch/pins:builds/b1/pins-main.json)" >/dev/null \
   && jq -e --arg c "$SHA_C" --arg e "$SHA_E" --arg b "$SHA_B" '
        .tree.sha == $c and (.feeds[] | select(.name == "f1") | .sha) == $e
        and (.feeds[] | select(.name == "f3") | .sha) == $b' \
        <<<"$(git -C "$r" show watch/pins:builds/b2/pins-main.json)" >/dev/null \
   && [[ "$(git -C "$r" log -1 --format='%an|%ae|%cn|%ce' watch/pins)" == "Test Committer|test@example.com|Test Committer|test@example.com" ]] \
   && [[ "$(git -C "$r" diff --name-only main..watch/pins | tr '\n' ' ')" == "builds/_shared/feeds.json builds/b1/pins-main.json builds/b2/pins-main.json " ]] \
   && git -C "$r" merge-base --is-ancestor main watch/pins \
   && git -C "$r" ls-remote --exit-code --heads origin watch/pins >/dev/null; then
  ok "update-pins: updates build pins and shared feeds, keeps overrides, opens one PR from main"
else ng "update-pins: updates build pins and shared feeds, keeps overrides, opens one PR from main" "$out $(cat "$r/err")"; fi
if [[ "$(grep -c '/commits/' "$r/commit-calls")" == 5 ]]; then
  ok "update-pins: each repository and ref tip is asked once"
else ng "update-pins: each repository and ref tip is asked once" "$(cat "$r/commit-calls")"; fi
git -C "$r" show main:builds/_shared/feeds.json | sed "/\"f1\"/s/$SHA_A/$SHA_D/" >"$r/exp-shared.json"
git -C "$r" show watch/pins:builds/_shared/feeds.json >"$r/got-shared.json"
git -C "$r" show main:builds/b1/pins-main.json | sed "/\"tree\"/s/$SHA_A/$SHA_C/; /\"f2\"/s/$SHA_B/$SHA_E/" >"$r/exp-b1.json"
git -C "$r" show watch/pins:builds/b1/pins-main.json >"$r/got-b1.json"
git -C "$r" show main:builds/b2/pins-main.json | sed "/\"tree\"/s/$SHA_A/$SHA_C/; /\"f1\"/s/$SHA_B/$SHA_E/" >"$r/exp-b2.json"
git -C "$r" show watch/pins:builds/b2/pins-main.json >"$r/got-b2.json"
if cmp -s "$r/exp-shared.json" "$r/got-shared.json" && cmp -s "$r/exp-b1.json" "$r/got-b1.json" \
   && cmp -s "$r/exp-b2.json" "$r/got-b2.json"; then
  ok "update-pins: only the changed sha values are replaced, format kept"
else ng "update-pins: only the changed sha values are replaced, format kept" "$(diff -u "$r/exp-b1.json" "$r/got-b1.json" || true)"; fi
printf '[[{"number":77,"head":{"ref":"watch/pins","repo":{"full_name":"o/r"}}}]]\n' >"$r/fx/pulls-pages.json"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
before="$(git -C "$r" rev-parse watch/pins)"
before_remote="$(git -C "$r" ls-remote origin refs/heads/watch/pins)"
if out="$(pins_run)" && [[ "$out" == "pr=" && ! -e "$r/fx/pr-request.json" && ! -e "$r/fx/pr-patch.json" \
   && "$(git -C "$r" rev-parse watch/pins)" == "$before" \
   && "$(git -C "$r" ls-remote origin refs/heads/watch/pins)" == "$before_remote" ]] \
   && ! grep -qE '^(PATCH|POST) ' "$r/gh-calls"; then
  ok "update-pins: an open PR with the same content is left alone"
else ng "update-pins: an open PR with the same content is left alone" "$out $(cat "$r/err")"; fi
tip o_f2 m "$SHA_F"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
before_main="$(git -C "$r" rev-parse main)"
if out="$(pins_run)" && [[ "$out" == "pr=77" && ! -e "$r/fx/pr-request.json" ]] \
   && grep -q '^PATCH repos/o/r/pulls/77$' "$r/gh-calls" \
   && jq -e --arg new "${SHA_F:0:12}" '.body | contains("builds/b1/pins-main.json") and contains($new)' "$r/fx/pr-patch.json" >/dev/null \
   && jq -e --arg f "$SHA_F" '(.feeds[] | select(.name == "f2") | .sha) == $f' \
        <<<"$(git -C "$r" show watch/pins:builds/b1/pins-main.json)" >/dev/null \
   && git -C "$r" merge-base --is-ancestor "$before_main" watch/pins \
   && [[ "$(git -C "$r" rev-list --count "$before_main"..watch/pins)" == 1 ]] \
   && [[ "$(git -C "$r" ls-remote origin refs/heads/watch/pins | cut -f1)" == "$(git -C "$r" rev-parse watch/pins)" ]]; then
  ok "update-pins: an open PR is rebuilt and force pushed when an upstream tip moves"
else ng "update-pins: an open PR is rebuilt and force pushed when an upstream tip moves" "$out $(cat "$r/err")"; fi
git -C "$r" checkout -q main
printf 'note\n' >"$r/NOTE.md"
git -C "$r" add NOTE.md
git -C "$r" commit -qm "advance main"
git -C "$r" push -q origin main
main_new="$(git -C "$r" rev-parse main)"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
if out="$(pins_run)" && [[ "$out" == "pr=77" && ! -e "$r/fx/pr-request.json" && -e "$r/fx/pr-patch.json" ]] \
   && grep -q '^PATCH repos/o/r/pulls/77$' "$r/gh-calls" \
   && git -C "$r" merge-base --is-ancestor "$main_new" watch/pins \
   && [[ "$(git -C "$r" rev-list --count "$main_new"..watch/pins)" == 1 ]] \
   && jq -e --arg f "$SHA_F" '(.feeds[] | select(.name == "f2") | .sha) == $f' \
        <<<"$(git -C "$r" show watch/pins:builds/b1/pins-main.json)" >/dev/null \
   && [[ "$(git -C "$r" ls-remote origin refs/heads/watch/pins | cut -f1)" == "$(git -C "$r" rev-parse watch/pins)" ]]; then
  ok "update-pins: an open PR is rebuilt from the new main tip when main moves"
else ng "update-pins: an open PR is rebuilt from the new main tip when main moves" "$out $(cat "$r/err")"; fi
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
before="$(git -C "$r" rev-parse watch/pins)"
before_remote="$(git -C "$r" ls-remote origin refs/heads/watch/pins)"
if out="$(pins_run)" && [[ "$out" == "pr=" && ! -e "$r/fx/pr-request.json" && ! -e "$r/fx/pr-patch.json" \
   && "$(git -C "$r" rev-parse watch/pins)" == "$before" \
   && "$(git -C "$r" ls-remote origin refs/heads/watch/pins)" == "$before_remote" ]]; then
  ok "update-pins: an open PR is left alone when neither main nor upstream moves"
else ng "update-pins: an open PR is left alone when neither main nor upstream moves" "$out $(cat "$r/err")"; fi
git -C "$r" checkout -q watch/pins
git -C "$r" commit -q --allow-empty -m extra
extra="$(git -C "$r" rev-parse HEAD)"
git -C "$r" push -q origin watch/pins
git -C "$r" checkout -q main
printf '[[]]\n' >"$r/fx/pulls-pages.json"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
if out="$(pins_run)" && [[ "$out" == "pr=42" ]] && ! git -C "$r" merge-base --is-ancestor "$extra" watch/pins \
   && [[ "$(git -C "$r" rev-list --count main..watch/pins)" == 1 ]] \
   && [[ "$(git -C "$r" log -1 --format=%s watch/pins)" == "Update the main pins to the upstream tips" ]]; then
  ok "update-pins: a leftover branch without an open PR is replaced from main"
else ng "update-pins: a leftover branch without an open PR is replaced from main" "$out $(cat "$r/err")"; fi
tip o_t1 m "$SHA_A"
tip o_f1 m "$SHA_A"
tip o_f2 m "$SHA_B"
tip fork_f1 x "$SHA_B"
tip o_f3 m "$SHA_B"
printf '[[]]\n' >"$r/fx/pulls-pages.json"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
before_remote="$(git -C "$r" ls-remote origin refs/heads/watch/pins)"
if out="$(pins_run)" && [[ "$out" == "pr=" && ! -e "$r/fx/pr-request.json" \
   && "$(git -C "$r" rev-parse HEAD)" == "$(git -C "$r" rev-parse main)" \
   && "$(git -C "$r" ls-remote origin refs/heads/watch/pins)" == "$before_remote" ]]; then
  ok "update-pins: no empty commit when the main pins are already at the tips"
else ng "update-pins: no empty commit when the main pins are already at the tips" "$out $(cat "$r/err")"; fi
tip o_f2 m "$SHA_F"
git -C "$r" checkout -q main
sed -i "s/$SHA_B/$SHA_F/" "$r/builds/b1/pins-main.json"
git -C "$r" add builds/b1/pins-main.json
git -C "$r" commit -qm "pins already at the tips"
git -C "$r" push -q origin main
git -C "$r" reset -q --soft HEAD~1
git -C "$r" checkout -q HEAD -- builds/b1/pins-main.json
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
before_remote="$(git -C "$r" ls-remote origin refs/heads/watch/pins)"
if out="$(pins_run)" && [[ "$out" == "pr=" && ! -e "$r/fx/pr-request.json" \
   && "$(git -C "$r" ls-remote origin refs/heads/watch/pins)" == "$before_remote" ]]; then
  ok "update-pins: reads the pins from the fetched main tip"
else ng "update-pins: reads the pins from the fetched main tip" "$out $(cat "$r/err")"; fi
git -C "$r" checkout -q watch/pins
printf 'stray\n' >"$r/STRAY.md"
git -C "$r" add STRAY.md
git -C "$r" commit -qm stray
git -C "$r" push -q origin watch/pins
git -C "$r" checkout -q main
printf '[[{"number":88,"head":{"ref":"watch/pins","repo":{"full_name":"o/r"}}}]]\n' >"$r/fx/pulls-pages.json"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
if out="$(pins_run)" && [[ "$out" == "pr=" && ! -e "$r/fx/pr-request.json" && -e "$r/fx/pr-patch.json" ]] \
   && jq -e '.state == "closed" and (keys == ["state"])' "$r/fx/pr-patch.json" >/dev/null \
   && grep -q '^PATCH repos/o/r/pulls/88$' "$r/gh-calls" \
   && ! git -C "$r" ls-remote --exit-code --heads origin watch/pins >/dev/null 2>&1 \
   && ! git -C "$r" show-ref --verify --quiet refs/heads/watch/pins; then
  ok "update-pins: an open PR is closed and its branch deleted when main already has the pins"
else ng "update-pins: an open PR is closed and its branch deleted when main already has the pins" "$out $(cat "$r/err")"; fi
tip o_f2 m "$SHA_E"
printf '43\n' >"$r/fx/new-pr-number"
printf '[[]]\n' >"$r/fx/pulls-pages.json"
rm -f "$r/fx/pr-request.json" "$r/fx/pr-patch.json"
: >"$r/gh-calls"
if out="$(pins_run)" && [[ "$out" == "pr=43" ]] \
   && jq -e '.head == "watch/pins" and .base == "main"' "$r/fx/pr-request.json" >/dev/null \
   && jq -e --arg f "$SHA_E" '(.feeds[] | select(.name == "f2") | .sha) == $f' \
        <<<"$(git -C "$r" show watch/pins:builds/b1/pins-main.json)" >/dev/null \
   && [[ "$(git -C "$r" ls-remote origin refs/heads/watch/pins | cut -f1)" == "$(git -C "$r" rev-parse watch/pins)" ]]; then
  ok "update-pins: a new PR is opened after the closed PR's branch is deleted"
else ng "update-pins: a new PR is opened after the closed PR's branch is deleted" "$out $(cat "$r/err")"; fi
rm -rf "$r"

# --- update-pins: a pins format that is not one entry per line fails ----
r="$(fixture)"
SHA_G=7777777777777777777777777777777777777777
mkdir -p "$r/fakebin"
printf '{"feeds":[{"name":"f1","repo":"https://github.com/o/f1.git","ref":"m","sha":"%s"}]}\n' "$SHA_A" >"$r/builds/_shared/feeds.json"
cat >"$r/builds/b1/pins-main.json" <<EOF
{
  "tree": {"name": "t1", "repo": "https://github.com/o/t1.git", "ref": "m", "sha": "$SHA_A"},
  "shared": ["_shared/feeds.json"],
  "feeds": [
    {
      "name": "f2",
      "repo": "https://github.com/o/f2.git",
      "ref": "m",
      "sha": "$SHA_B"
    }
  ]
}
EOF
cat >"$r/fakebin/gh" <<GH
#!/usr/bin/env bash
[[ "\$1" == api ]] && shift
path="" jqx=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --paginate|--slurp) shift ;;
    --jq) jqx="\$2"; shift 2 ;;
    *) path="\$1"; shift ;;
  esac
done
printf '%s\n' "\$path" >>"$r/gh-calls"
case "\$path" in
  "repos/o/r/pulls?state=open&per_page=100") printf '[[]]\n'; exit 0 ;;
  "repos/o/t1/commits/m") sha="$SHA_A" ;;
  "repos/o/f1/commits/m") sha="$SHA_A" ;;
  "repos/o/f2/commits/m") sha="$SHA_G" ;;
  *) echo "fake gh: \$path" >&2; exit 1 ;;
esac
if [[ -n "\${jqx:-}" ]]; then jq -r "\$jqx" <<<"{\"sha\": \"\$sha\"}"; else printf '{"sha": "%s"}\n' "\$sha"; fi
GH
chmod +x "$r/fakebin/gh"
git -C "$r" init -q -b main
git -C "$r" config user.email t@example.com
git -C "$r" config user.name t
git -C "$r" add -A
git -C "$r" commit -qm base
git init -q --bare "$r/remote.git"
git -C "$r" remote add origin "$r/remote.git"
git -C "$r" push -q -u origin main
: >"$r/gh-calls"
if out="$(pins_run)"; then
  ng "update-pins: a feed spanning several lines fails without opening a PR or pushing" "$out"
elif ! grep -q "builds/b1/pins-main.json: f2: expected sha $SHA_G" "$r/err"; then
  ng "update-pins: a feed spanning several lines fails without opening a PR or pushing" "$(cat "$r/err")"
elif grep -qE '^(POST|PATCH) ' "$r/gh-calls" \
   || git -C "$r" ls-remote --exit-code --heads origin watch/pins >/dev/null 2>&1 \
   || git -C "$r" show-ref --verify --quiet refs/heads/watch/pins; then
  ng "update-pins: a feed spanning several lines fails without opening a PR or pushing" "$(cat "$r/gh-calls")"
else
  ok "update-pins: a feed spanning several lines fails without opening a PR or pushing"
fi
rm -rf "$r"

# --- workflows check out before running scripts ---------------------------
if out="$(python3 - "$SRC" <<'PY'
import pathlib
import sys
import yaml

root = pathlib.Path(sys.argv[1])
bad = []
for wf in sorted((root / ".github" / "workflows").glob("*.yml")):
    data = yaml.safe_load(wf.read_text(encoding="utf-8")) or {}
    for job_name, job in (data.get("jobs") or {}).items():
        if not isinstance(job, dict):
            continue
        checked_out = False
        for step in job.get("steps") or []:
            if not isinstance(step, dict):
                continue
            uses = step.get("uses")
            if isinstance(uses, str) and uses.startswith("actions/checkout@"):
                checked_out = True
            run = step.get("run")
            if isinstance(run, str) and "scripts/" in run and not checked_out:
                bad.append(f"{wf.name}: {job_name}: {step.get('name', 'unnamed step')}")
if bad:
    print("\n".join(bad))
    sys.exit(1)
PY
)"; then
  ok "workflows: check out before running scripts"
else
  ng "workflows: check out before running scripts" "$out"
fi

# --- workflow settings ------------------------------------------------
if out="$(python3 - "$SRC" <<'PY'
import pathlib
import re
import sys
import yaml

root = pathlib.Path(sys.argv[1])
wf = root / ".github" / "workflows"
bad = []

def load(name):
    return yaml.safe_load((wf / name).read_text(encoding="utf-8")) or {}

def step_run(data, job, name):
    for step in (data.get("jobs") or {}).get(job, {}).get("steps") or []:
        if isinstance(step, dict) and step.get("name") == name:
            return step.get("run") or ""
    bad.append(f"{job}: no step {name}")
    return ""

# pr-build.yml: the Checks wait looks at the tested commit only and skips
# runs waiting for approval.
pb = load("pr-build.yml")
wait = step_run(pb, "merge", "Wait for Checks on the tested commit")
for needle in ["head_sha=$HEAD_SHA", ".head_sha == $sha", '.conclusion != "action_required"']:
    if needle not in wait:
        bad.append(f"pr-build.yml: Checks wait lacks {needle}")

# pages.yml: the Decide hash covers the inputs of the push paths.
pg = load("pages.yml")
on = pg.get(True, pg.get("on")) or {}
push_paths = [str(p) for p in ((on.get("push") or {}).get("paths") or [])]
decide = step_run(pg, "site", "Decide")
m = re.search(r'inputs="\$\(cat ([^|]+)\| sha256sum', decide)
if not m:
    bad.append("pages.yml: Decide has no inputs hash")
else:
    tokens = set(m.group(1).split())
    mapped = {p.replace("/**", "/*") for p in push_paths}
    if "index.json" not in tokens:
        bad.append("pages.yml: inputs does not hash index.json")
    if tokens - {"index.json"} != mapped:
        bad.append(f"pages.yml: inputs {sorted(tokens - {'index.json'})} do not match push paths {sorted(mapped)}")
# pages.yml: a pull request assembles the site for every input that changes
# it, so the pull_request paths are the push paths.
pr_paths = [str(p) for p in ((on.get("pull_request") or {}).get("paths") or [])]
if sorted(pr_paths) != sorted(push_paths):
    bad.append(f"pages.yml: pull_request paths {sorted(pr_paths)} do not match push paths {sorted(push_paths)}")
if bad:
    print("\n".join(bad))
    sys.exit(1)
PY
)"; then
  ok "workflows: Checks wait and Pages inputs"
else
  ng "workflows: Checks wait and Pages inputs" "$out"
fi

# --- workflow expressions and shell decisions ----------------------------
if out="$(python3 - "$SRC" <<'PY'
import hashlib
import json
import math
import os
import pathlib
import re
import subprocess
import sys
import tempfile

import yaml


class ExprError(Exception):
    pass


def tokenize(text):
    tokens = []
    i = 0
    while i < len(text):
        c = text[i]
        if c.isspace():
            i += 1
            continue
        if c == "'":
            i += 1
            buf = []
            while i < len(text):
                if text[i] == "'":
                    if i + 1 < len(text) and text[i + 1] == "'":
                        buf.append("'")
                        i += 2
                        continue
                    i += 1
                    break
                buf.append(text[i])
                i += 1
            else:
                raise ExprError("unterminated string")
            tokens.append(("str", "".join(buf)))
            continue
        if c.isdigit() or (c == "-" and i + 1 < len(text) and text[i + 1].isdigit()):
            m = re.match(r"-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?", text[i:])
            raw = m.group(0)
            value = float(raw) if ("." in raw or "e" in raw.lower()) else int(raw)
            tokens.append(("num", value))
            i += len(raw)
            continue
        if c.isalpha() or c == "_":
            m = re.match(r"[A-Za-z_][A-Za-z0-9_-]*", text[i:])
            raw = m.group(0)
            tokens.append(("ident", raw))
            i += len(raw)
            continue
        two = text[i:i + 2]
        if two in ("==", "!=", "<=", ">=", "&&", "||"):
            tokens.append(("op", two))
            i += 2
            continue
        if c in "()[],.!<>":
            tokens.append(("op", c))
            i += 1
            continue
        raise ExprError(f"unexpected character {c!r}")
    tokens.append(("eof", None))
    return tokens


class Parser:
    def __init__(self, text):
        self.tokens = tokenize(text)
        self.pos = 0

    def peek(self):
        return self.tokens[self.pos]

    def next(self):
        tok = self.tokens[self.pos]
        self.pos += 1
        return tok

    def match_op(self, op):
        if self.peek() == ("op", op):
            self.pos += 1
            return True
        return False

    def expect_op(self, op):
        if not self.match_op(op):
            raise ExprError(f"expected {op!r} at {self.peek()!r}")

    def parse(self):
        node = self.parse_or()
        if self.peek()[0] != "eof":
            raise ExprError(f"unexpected token {self.peek()!r}")
        return node

    def parse_or(self):
        node = self.parse_and()
        while self.match_op("||"):
            node = ("binary", "||", node, self.parse_and())
        return node

    def parse_and(self):
        node = self.parse_equality()
        while self.match_op("&&"):
            node = ("binary", "&&", node, self.parse_equality())
        return node

    def parse_equality(self):
        node = self.parse_relational()
        while self.peek()[0] == "op" and self.peek()[1] in ("==", "!="):
            op = self.next()[1]
            node = ("binary", op, node, self.parse_relational())
        return node

    def parse_relational(self):
        node = self.parse_unary()
        while self.peek()[0] == "op" and self.peek()[1] in ("<", "<=", ">", ">="):
            op = self.next()[1]
            node = ("binary", op, node, self.parse_unary())
        return node

    def parse_unary(self):
        if self.match_op("!"):
            return ("not", self.parse_unary())
        return self.parse_postfix()

    def parse_postfix(self):
        node = self.parse_primary()
        while True:
            if self.match_op("."):
                tok = self.next()
                if tok[0] != "ident":
                    raise ExprError(f"expected property name after '.' at {tok!r}")
                node = ("member", node, ("lit", tok[1]))
            elif self.match_op("["):
                key = self.parse_or()
                self.expect_op("]")
                node = ("member", node, key)
            else:
                return node

    def parse_primary(self):
        tok = self.next()
        if tok[0] in ("str", "num"):
            return ("lit", tok[1])
        if tok[0] == "ident":
            name = tok[1]
            if name == "null":
                return ("lit", None)
            if name == "true":
                return ("lit", True)
            if name == "false":
                return ("lit", False)
            if self.match_op("("):
                args = []
                if not self.match_op(")"):
                    args.append(self.parse_or())
                    while self.match_op(","):
                        args.append(self.parse_or())
                    self.expect_op(")")
                return ("call", name, args)
            return ("ref", name)
        if tok == ("op", "("):
            node = self.parse_or()
            self.expect_op(")")
            return node
        raise ExprError(f"unexpected token {tok!r}")


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def is_nan(value):
    return isinstance(value, float) and math.isnan(value)


def to_number(value):
    if value is None:
        return 0
    if isinstance(value, bool):
        return 1 if value else 0
    if is_number(value):
        return value
    if isinstance(value, str):
        if value == "":
            return 0
        if not re.fullmatch(r"-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?", value):
            return float("nan")
        return float(value)
    return float("nan")


def is_truthy(value):
    if value is None or value is False:
        return False
    if value is True:
        return True
    if is_number(value):
        return value != 0 and not is_nan(value)
    if isinstance(value, str):
        return value != ""
    return True


def values_equal(a, b):
    if isinstance(a, str) and isinstance(b, str):
        return a.casefold() == b.casefold()
    if a is None and b is None:
        return True
    if isinstance(a, bool) and isinstance(b, bool):
        return a == b
    if is_number(a) and is_number(b):
        if is_nan(a) or is_nan(b):
            return False
        return a == b
    if isinstance(a, (list, dict)) or isinstance(b, (list, dict)):
        return a is b
    na, nb = to_number(a), to_number(b)
    if is_nan(na) or is_nan(nb):
        return False
    return na == nb


def compare_relational(a, b, op):
    if isinstance(a, str) and isinstance(b, str):
        x, y = a.casefold(), b.casefold()
    else:
        x, y = to_number(a), to_number(b)
        if is_nan(x) or is_nan(y):
            return False
    if op == "<":
        return x < y
    if op == "<=":
        return x <= y
    if op == ">":
        return x > y
    return x >= y


def to_string(value):
    if value is None:
        return ""
    if value is True:
        return "true"
    if value is False:
        return "false"
    if isinstance(value, str):
        return value
    if isinstance(value, float):
        if is_nan(value):
            return "NaN"
        if value.is_integer():
            return str(int(value))
        return repr(value)
    if isinstance(value, int):
        return str(value)
    # Arrays and objects are not converted to a string.
    return None


def fn_format(args):
    fmt = to_string(args[0]) if args else ""
    if fmt is None:
        raise ExprError("format template is not a string")
    values = args[1:]
    out = []
    i = 0
    while i < len(fmt):
        if fmt.startswith("{{", i):
            out.append("{")
            i += 2
        elif fmt.startswith("}}", i):
            out.append("}")
            i += 2
        elif fmt[i] == "{":
            j = fmt.find("}", i)
            if j < 0:
                raise ExprError("unterminated format placeholder")
            spec = fmt[i + 1:j]
            if not spec.isdigit():
                raise ExprError(f"bad format placeholder {{{spec}}}")
            idx = int(spec)
            if idx < len(values):
                piece = to_string(values[idx])
                if piece is None:
                    raise ExprError("format value is not a string")
            else:
                piece = ""
            out.append(piece)
            i = j + 1
        else:
            out.append(fmt[i])
            i += 1
    return "".join(out)


STATUS_FUNCTIONS = ("always", "success", "failure", "cancelled")


def has_status_function(node):
    kind = node[0]
    if kind == "call":
        if node[1].lower() in STATUS_FUNCTIONS:
            return True
        return any(has_status_function(arg) for arg in node[2])
    if kind == "member":
        return has_status_function(node[1]) or has_status_function(node[2])
    if kind == "not":
        return has_status_function(node[1])
    if kind == "binary":
        return has_status_function(node[2]) or has_status_function(node[3])
    return False


def need_results(ctx):
    needs = ctx.get("needs")
    if not isinstance(needs, dict):
        return []
    results = []
    for entry in needs.values():
        if isinstance(entry, dict) and entry.get("result") is not None:
            results.append(entry["result"])
        else:
            results.append("success")
    return results


# success(), failure() and cancelled() are independent: a failed ancestor
# makes failure() true even when the workflow was also cancelled.
def status_success(ctx):
    if "__status__" in ctx:
        return ctx["__status__"] == "success"
    return all(result == "success" for result in need_results(ctx))


def status_failure(ctx):
    if "__status__" in ctx:
        return ctx["__status__"] == "failure"
    return any(result == "failure" for result in need_results(ctx))


def status_cancelled(ctx):
    if "__status__" in ctx:
        return ctx["__status__"] == "cancelled"
    return any(result == "cancelled" for result in need_results(ctx))


def call_function(name, args, ctx):
    key = name.lower()
    if key == "always":
        return True
    if key == "success":
        return status_success(ctx)
    if key == "failure":
        return status_failure(ctx)
    if key == "cancelled":
        return status_cancelled(ctx)
    if key == "format":
        return fn_format(args)
    if key == "fromjson":
        value = args[0] if args else None
        if isinstance(value, str):
            return json.loads(value)
        return value
    if key == "tojson":
        value = args[0] if args else None
        return json.dumps(value, ensure_ascii=False, indent=2)
    if key == "contains":
        search = args[0] if len(args) > 0 else None
        item = args[1] if len(args) > 1 else None
        if isinstance(search, list):
            return any(values_equal(x, item) for x in search)
        search_string = to_string(search)
        item_string = to_string(item)
        if search_string is None or item_string is None:
            return False
        return item_string.casefold() in search_string.casefold()
    if key == "startswith":
        search = args[0] if len(args) > 0 else None
        value = args[1] if len(args) > 1 else None
        search_string = to_string(search)
        value_string = to_string(value)
        if search_string is None or value_string is None:
            return False
        return search_string.casefold().startswith(value_string.casefold())
    if key == "endswith":
        search = args[0] if len(args) > 0 else None
        value = args[1] if len(args) > 1 else None
        search_string = to_string(search)
        value_string = to_string(value)
        if search_string is None or value_string is None:
            return False
        return search_string.casefold().endswith(value_string.casefold())
    if key == "join":
        array = args[0] if len(args) > 0 else []
        sep = to_string(args[1]) if len(args) > 1 else ","
        if sep is None:
            raise ExprError("join separator is not a string")
        if not isinstance(array, list):
            value = to_string(array)
            if value is None:
                raise ExprError("join value is not an array or a string")
            return value
        parts = []
        for item in array:
            value = to_string(item)
            if value is None:
                raise ExprError("join element is not a string")
            parts.append(value)
        return sep.join(parts)
    raise ExprError(f"unknown function {name}")


def get_member(obj, key):
    if obj is None:
        return None
    if isinstance(obj, dict):
        if key in obj:
            return obj[key]
        return None
    if isinstance(obj, list):
        if is_number(key) and float(key).is_integer():
            idx = int(key)
            if 0 <= idx < len(obj):
                return obj[idx]
        return None
    return None


def eval_node(node, ctx):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "ref":
        return ctx.get(node[1])
    if kind == "member":
        return get_member(eval_node(node[1], ctx), eval_node(node[2], ctx))
    if kind == "not":
        return not is_truthy(eval_node(node[1], ctx))
    if kind == "call":
        args = [eval_node(arg, ctx) for arg in node[2]]
        return call_function(node[1], args, ctx)
    if kind == "binary":
        op, left, right = node[1], node[2], node[3]
        if op == "&&":
            lv = eval_node(left, ctx)
            return lv if not is_truthy(lv) else eval_node(right, ctx)
        if op == "||":
            lv = eval_node(left, ctx)
            return lv if is_truthy(lv) else eval_node(right, ctx)
        lv, rv = eval_node(left, ctx), eval_node(right, ctx)
        if op == "==":
            return values_equal(lv, rv)
        if op == "!=":
            return not values_equal(lv, rv)
        return compare_relational(lv, rv, op)
    raise ExprError(f"bad node {node!r}")


def evaluate(text, ctx):
    return eval_node(Parser(text).parse(), ctx)


def interpolate(template, ctx):
    if not isinstance(template, str):
        value = to_string(template)
        if value is None:
            raise ExprError("template value is not a string")
        return value
    out = []
    pos = 0
    for m in re.finditer(r"\$\{\{(.*?)\}\}", template, re.S):
        out.append(template[pos:m.start()])
        value = to_string(evaluate(m.group(1).strip(), ctx))
        if value is None:
            raise ExprError("interpolated value is not a string")
        out.append(value)
        pos = m.end()
    out.append(template[pos:])
    return "".join(out)


def expression_text(template):
    if not isinstance(template, str):
        return None
    m = re.fullmatch(r"\s*\$\{\{(.*?)\}\}\s*", template, re.S)
    if m:
        return m.group(1).strip()
    return template.strip()


def eval_if(template, ctx):
    node = Parser(expression_text(template)).parse()
    if not has_status_function(node) and not status_success(ctx):
        return False
    return is_truthy(eval_node(node, ctx))


def eval_env(template, ctx):
    return interpolate(template, ctx)


def workflow(root, name):
    return yaml.safe_load((root / ".github" / "workflows" / name).read_text(encoding="utf-8")) or {}


def at(obj, *path):
    cur = obj
    for part in path:
        if isinstance(cur, list):
            cur = cur[part]
        else:
            if part not in cur:
                raise KeyError(f"missing {part!r} in {cur!r}")
            cur = cur[part]
    return cur


def find_step(data, job, *, step_id=None, name=None, uses=None):
    for step in at(data, "jobs", job, "steps") or []:
        if not isinstance(step, dict):
            continue
        if step_id is not None and step.get("id") == step_id:
            return step
        if name is not None and step.get("name") == name:
            return step
        if uses is not None and str(step.get("uses", "")).startswith(uses):
            return step
    raise KeyError(f"no step in {job}: id={step_id} name={name} uses={uses}")


def needs_set(value):
    if value is None:
        return set()
    if isinstance(value, list):
        return set(value)
    return {value}


def build_ctx(event_name, *, channel=None, build=None, publish=None, builder_ref=None,
              ref="refs/heads/main", private=False, repository="NoahBSakane/myusen"):
    inputs = {}
    if channel is not None:
        inputs["channel"] = channel
    if build is not None:
        inputs["build"] = build
    if publish is not None:
        inputs["publish"] = publish
    if builder_ref is not None:
        inputs["builder_ref"] = builder_ref
    return {
        "github": {
            "event_name": event_name,
            "ref": ref,
            "repository": repository,
            "sha": "1111111111111111111111111111111111111111",
            "event": {"repository": {"private": private}},
        },
        "inputs": inputs,
    }


def with_status(ctx, status):
    out = dict(ctx)
    out["__status__"] = status
    return out


def with_need_results(ctx, **results):
    out = dict(ctx)
    needs = {}
    for name, entry in (ctx.get("needs") or {}).items():
        needs[name] = dict(entry) if isinstance(entry, dict) else {}
    for name, result in results.items():
        needs.setdefault(name, {})["result"] = result
    out["needs"] = needs
    return out


def run_step_script(script, cwd, env_extra):
    env = os.environ.copy()
    env.update(env_extra)
    return subprocess.run(["bash", "-c", script], cwd=cwd, env=env, text=True,
                          capture_output=True)


def parse_github_output(path):
    result = {}
    for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            result[key] = value
    return result


def run_tests():
    root = pathlib.Path(sys.argv[1])
    bad = []

    def check(label, got, want):
        if got != want:
            bad.append(f"{label}: got {got!r}, want {want!r}")

    # --- evaluator rules from the Actions expression specification ---
    check("&& returns the left operand when falsy", evaluate("'' && 'x'", {}), "")
    check("&& returns the right operand when truthy", evaluate("'a' && 'x'", {}), "x")
    check("|| returns the left operand when truthy", evaluate("'a' || 'x'", {}), "a")
    check("|| returns the right operand when falsy", evaluate("'' || 'x'", {}), "x")
    check("string comparison ignores case", evaluate("'ABC' == 'abc'", {}), True)
    check("null equals empty string", evaluate("null == ''", {}), True)
    check("null equals zero", evaluate("null == 0", {}), True)
    check("false equals zero", evaluate("false == 0", {}), True)
    check("true equals one", evaluate("true == 1", {}), True)
    check("numeric string equals number", evaluate("'1' == 1", {}), True)
    check("string true does not equal boolean true", evaluate("'true' == true", {}), False)
    check("non-number string is not equal to zero", evaluate("'x' == 0", {}), False)
    check("toJSON and fromJSON round trip", evaluate("fromJSON(toJSON(fromJSON('[1, \"a\"]')))", {}), [1, "a"])
    check("format replaces placeholders", evaluate("format('-pr-{0}-{1}', 'a', 2)", {}), "-pr-a-2")
    check("contains on an object does not stringify it",
          evaluate("contains(fromJSON('{}'), '{}')", {}), False)
    check("startsWith on an array does not stringify it",
          evaluate("startsWith(fromJSON('[1]'), '[')", {}), False)
    check("endsWith on an array does not stringify it",
          evaluate("endsWith(fromJSON('[1]'), ']')", {}), False)
    check("contains matches an array element",
          evaluate("contains(fromJSON('[\"a\",\"b\"]'), 'B')", {}), True)
    check("contains compares array elements by value",
          evaluate("contains(fromJSON('[1,2]'), 2)", {}), True)
    check("contains does not match part of an array element",
          evaluate("contains(fromJSON('[10]'), 1)", {}), False)
    check("contains on a string ignores case",
          evaluate("contains('Hello', 'ELL')", {}), True)
    check("contains on an object is false even for its JSON text",
          evaluate("contains(fromJSON('{\"a\":1}'), 'a')", {}), False)
    check("startsWith on a string ignores case",
          evaluate("startsWith('Hello', 'he')", {}), True)
    check("startsWith casts primitive values",
          evaluate("startsWith(123, 1)", {}), True)
    check("startsWith on an object is false",
          evaluate("startsWith(fromJSON('{}'), '{')", {}), False)
    check("endsWith on a string ignores case",
          evaluate("endsWith('Hello', 'LO')", {}), True)
    check("endsWith on an object is false",
          evaluate("endsWith(fromJSON('{}'), '}')", {}), False)
    check("join joins array elements",
          evaluate("join(fromJSON('[\"a\",\"b\"]'), '-')", {}), "a-b")

    def need_ctx(result):
        return with_need_results(
            {"needs": {"dep": {"outputs": {"x": "1"}}}}, dep=result)

    for label, result, want in [
        ("all succeeded", "success", True),
        ("failed", "failure", False),
        ("cancelled", "cancelled", False),
        ("skipped", "skipped", False),
    ]:
        check(f"implicit success with needs: {label}",
              eval_if("needs.dep.outputs.x == '1'", need_ctx(result)), want)
    for label, expression, result, want in [
        ("success() on success", "success()", "success", True),
        ("success() on failure", "success()", "failure", False),
        ("success() on cancelled", "success()", "cancelled", False),
        ("success() on skipped", "success()", "skipped", False),
        ("failure() on failure", "failure()", "failure", True),
        ("failure() on success", "failure()", "success", False),
        ("failure() on cancelled", "failure()", "cancelled", False),
        ("failure() on skipped", "failure()", "skipped", False),
        ("cancelled() on cancelled", "cancelled()", "cancelled", True),
        ("cancelled() on failure", "cancelled()", "failure", False),
        ("always() on failure", "always()", "failure", True),
        ("always() on cancelled", "always()", "cancelled", True),
    ]:
        check(f"status function: {label}", evaluate(expression, need_ctx(result)), want)
    for label, build, checks, expression, want in [
        ("failure() on failure+cancelled", "failure", "cancelled", "failure()", True),
        ("cancelled() on failure+cancelled", "failure", "cancelled", "cancelled()", True),
        ("success() on failure+cancelled", "failure", "cancelled", "success()", False),
        ("always() on failure+cancelled", "failure", "cancelled", "always()", True),
        ("failure() on failure+skipped", "failure", "skipped", "failure()", True),
        ("cancelled() on failure+skipped", "failure", "skipped", "cancelled()", False),
        ("success() on failure+skipped", "failure", "skipped", "success()", False),
        ("failure() on cancelled+skipped", "cancelled", "skipped", "failure()", False),
        ("cancelled() on cancelled+skipped", "cancelled", "skipped", "cancelled()", True),
        ("success() on cancelled+skipped", "cancelled", "skipped", "success()", False),
        ("failure() on failure+success", "failure", "success", "failure()", True),
        ("success() on failure+success", "failure", "success", "success()", False),
        ("success() on all success", "success", "success", "success()", True),
        ("failure() on all success", "success", "success", "failure()", False),
        ("cancelled() on all success", "success", "success", "cancelled()", False),
    ]:
        ctx = {"needs": {"build": {"result": build}, "checks": {"result": checks}}}
        check(f"status function: {label}", evaluate(expression, ctx), want)
    mixed = {"needs": {"build": {"result": "failure", "outputs": {"x": "1"}},
                       "checks": {"result": "cancelled"}}}
    check("if with failure() on failure+cancelled needs",
          eval_if("failure() && needs.build.outputs.x == '1'", mixed), True)
    check("if with cancelled() on failure+cancelled needs",
          eval_if("cancelled()", mixed), True)
    check("implicit success on failure+cancelled needs",
          eval_if("needs.build.outputs.x == '1'", mixed), False)
    check("failure() removes the implicit success rule",
          eval_if("failure() && needs.dep.outputs.x == '1'", need_ctx("failure")), True)
    check("always() removes the implicit success rule",
          eval_if("always() && needs.dep.outputs.x == '1'", need_ctx("cancelled")), True)
    check("step with always() runs after a failed step",
          eval_if("always()", with_status({}, "failure")), True)
    check("step without a status function stops after a failed step",
          eval_if("env.PUBLISH == 'true'", with_status({"env": {"PUBLISH": "true"}}, "failure")), False)

    # --- build.yml ---
    b = workflow(root, "build.yml")
    group_t = at(b, "concurrency", "group")
    check("build concurrency on schedule",
          interpolate(group_t, build_ctx("schedule")),
          "build-refs/heads/main-main-all")
    check("build concurrency on push from the lab caller",
          interpolate(group_t, build_ctx("push", channel="lab", build="", publish=True, builder_ref="main")),
          "build-refs/heads/main-lab-all")
    check("build concurrency on manual publish=true",
          interpolate(group_t, build_ctx("workflow_dispatch", build="", publish=True)),
          "build-refs/heads/main-main-all")
    check("build concurrency on manual publish=false",
          interpolate(group_t, build_ctx("workflow_dispatch", build="b1", publish=False)),
          "build-refs/heads/main-main-b1")
    check("build concurrency on manual publish=false with builder_ref main",
          interpolate(group_t, build_ctx("workflow_dispatch", build="b1", publish=False, builder_ref="main")),
          "build-refs/heads/main-main-b1")
    check("build concurrency on a pull_request call",
          interpolate(group_t, build_ctx("pull_request", channel="main", build="b1", publish=False,
                                         builder_ref="1111111111111111111111111111111111111111",
                                         ref="refs/pull/1/merge")),
          "build-refs/pull/1/merge-main-b1")
    check("build concurrency on a dispatched PR Build",
          interpolate(group_t, build_ctx("workflow_dispatch", channel="main", build="b1", publish=False,
                                         builder_ref="1111111111111111111111111111111111111111")),
          "build-refs/heads/main-main-b1-pr-1111111111111111111111111111111111111111")

    plan_step = find_step(b, "plan", step_id="plan")
    only_t = at(plan_step, "env", "ONLY_CHANGED")
    check("build ONLY_CHANGED on its own schedule", eval_env(only_t, build_ctx("schedule")), "true")
    check("build ONLY_CHANGED on a called schedule", eval_env(only_t, build_ctx("schedule", channel="lab")), "false")
    check("build ONLY_CHANGED on a push call", eval_env(only_t, build_ctx("push", channel="lab")), "false")
    check("build ONLY_CHANGED on manual dispatch", eval_env(only_t, build_ctx("workflow_dispatch")), "false")

    publish_t = at(b, "jobs", "build", "env", "PUBLISH")
    check("build PUBLISH on its own schedule", eval_env(publish_t, build_ctx("schedule")), "true")
    check("build PUBLISH on a called schedule with publish=true",
          eval_env(publish_t, build_ctx("schedule", channel="lab", publish=True)), "true")
    check("build PUBLISH on a called schedule with publish=false",
          eval_env(publish_t, build_ctx("schedule", channel="lab", publish=False)), "false")
    check("build PUBLISH on manual dispatch with publish=true",
          eval_env(publish_t, build_ctx("workflow_dispatch", publish=True)), "true")
    check("build PUBLISH on manual dispatch with publish=false",
          eval_env(publish_t, build_ctx("workflow_dispatch", publish=False)), "false")
    check("build PUBLISH on a push call with publish=true",
          eval_env(publish_t, build_ctx("push", channel="lab", publish=True)), "true")
    check("build PUBLISH on a push call with publish=false",
          eval_env(publish_t, build_ctx("push", channel="lab", publish=False)), "false")
    check("build PUBLISH on a pull_request call",
          eval_env(publish_t, build_ctx("pull_request", channel="main", publish=False)), "false")

    build_if = at(b, "jobs", "build", "if")
    check("build job runs when any is true",
          eval_if(build_if, {"needs": {"plan": {"outputs": {"any": "true"}}}}), True)
    check("build job is skipped when any is false",
          eval_if(build_if, {"needs": {"plan": {"outputs": {"any": "false"}}}}), False)
    for result in ("failure", "cancelled", "skipped"):
        check(f"build job does not run when plan is {result}",
              eval_if(build_if, with_need_results(
                  {"needs": {"plan": {"outputs": {"any": "true"}}}}, plan=result)), False)

    matrix_t = at(b, "jobs", "build", "strategy", "matrix", "build")
    check("build matrix parses the JSON list",
          evaluate(expression_text(matrix_t), {"needs": {"plan": {"outputs": {"builds": '["b1","b2"]'}}}}),
          ["b1", "b2"])

    save_sources_if = at(find_step(b, "build", name="Save sources"), "if")
    for label, env_publish, grew, want in [
        ("publish and grew", "true", "1", True),
        ("publish and no growth", "true", "0", False),
        ("no publish", "false", "1", False),
    ]:
        check(f"build Save sources if: {label}",
              eval_if(save_sources_if, {"env": {"PUBLISH": env_publish},
                                        "steps": {"download": {"outputs": {"grew": grew}}}}),
              want)

    save_ccache_if = at(find_step(b, "build", name="Save ccache"), "if")
    for label, status, env_publish, outcome, want in [
        ("success", "success", "true", "success", True),
        ("always runs on failure", "failure", "true", "success", True),
        ("no publish", "success", "false", "success", False),
        ("ccache failed", "success", "true", "failure", False),
    ]:
        check(f"build Save ccache if: {label}",
              eval_if(save_ccache_if, with_status(
                  {"env": {"PUBLISH": env_publish},
                   "steps": {"ccache": {"outcome": outcome}}}, status)),
              want)

    upload_logs_if = at(find_step(b, "build", name="Upload build logs"), "if")
    for label, status, outcome, want in [
        ("failed make", "failure", "failure", True),
        ("successful run", "success", "failure", False),
        ("successful make", "failure", "success", False),
    ]:
        check(f"build Upload build logs if: {label}",
              eval_if(upload_logs_if, with_status(
                  {"steps": {"make": {"outcome": outcome}}}, status)),
              want)

    attest_if = at(find_step(b, "build", name="Attest build provenance"), "if")
    for label, env_publish, private, want in [
        ("public repo", "true", False, True),
        ("private repo", "true", True, False),
        ("no publish", "false", False, False),
    ]:
        check(f"build Attest if: {label}",
              eval_if(attest_if, {"env": {"PUBLISH": env_publish},
                                  "github": {"event": {"repository": {"private": private}}}}),
              want)

    for step_name in ("Publish pre-release", "Prune old pre-releases"):
        step_if = at(find_step(b, "build", name=step_name), "if")
        check(f"build {step_name} if: publish", eval_if(step_if, {"env": {"PUBLISH": "true"}}), True)
        check(f"build {step_name} if: no publish", eval_if(step_if, {"env": {"PUBLISH": "false"}}), False)
        check(f"build {step_name} if: stops after a failed step",
              eval_if(step_if, with_status({"env": {"PUBLISH": "true"}}, "failure")), False)

    # --- pr-build.yml ---
    pb = workflow(root, "pr-build.yml")
    pb_group = at(pb, "concurrency", "group")
    check("pr-build concurrency on pull_request",
          interpolate(pb_group, {"github": {"event_name": "pull_request",
                                            "event": {"pull_request": {"number": 42}}},
                                 "inputs": {}}),
          "pr-build-pull_request-42")
    check("pr-build concurrency on workflow_dispatch",
          interpolate(pb_group, {"github": {"event_name": "workflow_dispatch",
                                            "event": {}},
                                 "inputs": {"pr": "42"}}),
          "pr-build-workflow_dispatch-42")

    decide_if = at(pb, "jobs", "decide", "if")
    repo = "NoahBSakane/myusen"
    for label, ctx, want in [
        ("dispatched",
         {"github": {"event_name": "workflow_dispatch", "repository": repo, "event": {}}}, True),
        ("same repository non-draft",
         {"github": {"event_name": "pull_request", "repository": repo,
                     "event": {"pull_request": {"draft": False,
                                                "head": {"repo": {"full_name": repo}}}}}}, True),
        ("fork",
         {"github": {"event_name": "pull_request", "repository": repo,
                     "event": {"pull_request": {"draft": False,
                                                "head": {"repo": {"full_name": "other/r"}}}}}}, False),
        ("draft",
         {"github": {"event_name": "pull_request", "repository": repo,
                     "event": {"pull_request": {"draft": True,
                                                "head": {"repo": {"full_name": repo}}}}}}, False),
        ("draft fork",
         {"github": {"event_name": "pull_request", "repository": repo,
                     "event": {"pull_request": {"draft": True,
                                                "head": {"repo": {"full_name": "other/r"}}}}}}, False),
    ]:
        check(f"pr-build decide if: {label}", eval_if(decide_if, ctx), want)

    main_checkout_if = at(find_step(pb, "decide", uses="actions/checkout"), "if")
    check("pr-build main checkout if: dispatch",
          eval_if(main_checkout_if, {"github": {"event_name": "workflow_dispatch"}}), True)
    check("pr-build main checkout if: pull_request",
          eval_if(main_checkout_if, {"github": {"event_name": "pull_request"}}), False)

    start_checks_if = at(pb, "jobs", "start-checks", "if")
    check("pr-build start-checks if: any true",
          eval_if(start_checks_if, {"needs": {"decide": {"outputs": {"any": "true"}}}}), True)
    check("pr-build start-checks if: any false",
          eval_if(start_checks_if, {"needs": {"decide": {"outputs": {"any": "false"}}}}), False)
    for result in ("failure", "cancelled", "skipped"):
        check(f"pr-build start-checks if: decide {result}",
              eval_if(start_checks_if, with_need_results(
                  {"needs": {"decide": {"outputs": {"any": "true"}}}}, decide=result)), False)

    dispatch_checks_if = at(find_step(pb, "start-checks", name="Dispatch Checks"), "if")
    for label, event_name, by_hand, want in [
        ("dispatch automatic", "workflow_dispatch", "false", True),
        ("dispatch by hand", "workflow_dispatch", "true", False),
        ("pull_request automatic", "pull_request", "false", False),
        ("pull_request by hand", "pull_request", "true", False),
    ]:
        check(f"pr-build Dispatch Checks if: {label}",
              eval_if(dispatch_checks_if, {"github": {"event_name": event_name},
                                           "needs": {"decide": {"outputs": {"by_hand": by_hand}}}}),
              want)

    pb_build_if = at(pb, "jobs", "build", "if")
    check("pr-build build if: any true",
          eval_if(pb_build_if, {"needs": {"decide": {"outputs": {"any": "true"}}}}), True)
    check("pr-build build if: any false",
          eval_if(pb_build_if, {"needs": {"decide": {"outputs": {"any": "false"}}}}), False)
    for result in ("failure", "cancelled", "skipped"):
        check(f"pr-build build if: decide {result}",
              eval_if(pb_build_if, with_need_results(
                  {"needs": {"decide": {"outputs": {"any": "true"}}}}, decide=result)), False)

    pb_matrix_t = at(pb, "jobs", "build", "strategy", "matrix", "build")
    check("pr-build matrix parses the JSON list",
          evaluate(expression_text(pb_matrix_t),
                   {"needs": {"decide": {"outputs": {"builds": '["b1"]'}}}}),
          ["b1"])

    merge_if = at(pb, "jobs", "merge", "if")
    for label, any_value, by_hand, want in [
        ("automatic merge", "true", "false", True),
        ("by hand is not merged", "true", "true", False),
        ("nothing affected is not merged", "false", "false", False),
        ("nothing affected and by hand", "false", "true", False),
    ]:
        check(f"pr-build merge if: {label}",
              eval_if(merge_if, {"needs": {"decide": {"outputs": {"any": any_value,
                                                                   "by_hand": by_hand}}}}),
              want)
    for dep in ("decide", "build", "start-checks"):
        for result in ("failure", "cancelled", "skipped"):
            ctx = {"needs": {
                "decide": {"result": "success", "outputs": {"any": "true", "by_hand": "false"}},
                "build": {"result": "success"},
                "start-checks": {"result": "success"},
            }}
            ctx["needs"][dep]["result"] = result
            check(f"pr-build merge if: {dep} {result}", eval_if(merge_if, ctx), False)

    check("pr-build start-checks needs decide",
          needs_set(at(pb, "jobs", "start-checks", "needs")), {"decide"})
    check("pr-build build needs decide",
          needs_set(at(pb, "jobs", "build", "needs")), {"decide"})
    check("pr-build merge needs decide, build and start-checks",
          needs_set(at(pb, "jobs", "merge", "needs")), {"decide", "build", "start-checks"})

    start_builds_if = at(find_step(pb, "merge", name="Start the affected builds on main"), "if")
    check("pr-build Start affected builds if: merged",
          eval_if(start_builds_if, {"steps": {"merge": {"outputs": {"merged": "true"}}}}), True)
    check("pr-build Start affected builds if: not merged",
          eval_if(start_builds_if, {"steps": {"merge": {"outputs": {"merged": "false"}}}}), False)
    check("pr-build Start affected builds if: stops after a failed step",
          eval_if(start_builds_if, with_status(
              {"steps": {"merge": {"outputs": {"merged": "true"}}}}, "failure")), False)

    # --- pages.yml ---
    pg = workflow(root, "pages.yml")
    pages_group = at(pg, "concurrency", "group")
    check("pages concurrency on pull_request",
          interpolate(pages_group, {"github": {"event_name": "pull_request",
                                               "ref": "refs/pull/7/merge"}}),
          "pages-refs/pull/7/merge")
    for event_name in ("push", "schedule", "workflow_run", "workflow_dispatch"):
        check(f"pages concurrency on {event_name}",
              interpolate(pages_group, {"github": {"event_name": event_name,
                                                   "ref": "refs/heads/main"}}),
              "pages-site")

    assemble_if = at(find_step(pg, "site", step_id="assemble"), "if")
    upload_if = at(find_step(pg, "site", name="Upload the site"), "if")
    deploy_if = at(pg, "jobs", "deploy", "if")
    for label, assemble, deploy in [
        ("pull_request", "true", "false"),
        ("schedule changed", "true", "true"),
        ("schedule unchanged", "false", "false"),
    ]:
        ctx = {"steps": {"decide": {"outputs": {"assemble": assemble, "deploy": deploy}}},
               "needs": {"site": {"outputs": {"deploy": deploy}}}}
        check(f"pages assemble if: {label}", eval_if(assemble_if, ctx), assemble == "true")
        check(f"pages upload if: {label}", eval_if(upload_if, ctx), deploy == "true")
        check(f"pages deploy if: {label}", eval_if(deploy_if, ctx), deploy == "true")
    for result in ("failure", "cancelled", "skipped"):
        check(f"pages deploy if: site {result}",
              eval_if(deploy_if, {"needs": {"site": {"result": result,
                                                      "outputs": {"deploy": "true"}}}}), False)
    check("pages assemble if: stops after a failed step",
          eval_if(assemble_if, with_status(
              {"steps": {"decide": {"outputs": {"assemble": "true"}}}}, "failure")), False)
    check("pages upload if: stops after a failed step",
          eval_if(upload_if, with_status(
              {"steps": {"decide": {"outputs": {"deploy": "true"}}}}, "failure")), False)

    # --- sealed.yml ---
    sealed = workflow(root, "sealed.yml")
    sealed_build_t = at(find_step(sealed, "promote", name="Promote"), "env", "BUILD")
    check("sealed BUILD without an input", eval_env(sealed_build_t, {"inputs": {}}), "")
    check("sealed BUILD with an empty input", eval_env(sealed_build_t, {"inputs": {"build": ""}}), "")
    check("sealed BUILD with a build", eval_env(sealed_build_t, {"inputs": {"build": "b1"}}), "b1")

    # --- watch.yml ---
    watch = workflow(root, "watch.yml")
    pins_if = at(find_step(watch, "watch", name="Start PR Build for the pin update"), "if")
    check("watch pin build if: a pull request number",
          eval_if(pins_if, {"steps": {"pins": {"outputs": {"pr": "12"}}}}), True)
    check("watch pin build if: no pull request",
          eval_if(pins_if, {"steps": {"pins": {"outputs": {"pr": ""}}}}), False)
    check("watch pin build if: missing output",
          eval_if(pins_if, {"steps": {"pins": {"outputs": {}}}}), False)

    # --- shell decisions embedded in the workflows ---
    with tempfile.TemporaryDirectory() as tmp:
        td = pathlib.Path(tmp)
        # build.yml Plan step: ONLY_CHANGED picks changed.sh, otherwise plan.sh.
        (td / "scripts/build").mkdir(parents=True)
        changed = td / "scripts/build/changed.sh"
        changed.write_text(
            "#!/usr/bin/env bash\n"
            "printf 'changed argc=%s args=%s\\n' \"$#\" \"$*\" >>\"$FAKE_LOG\"\n"
            "printf 'builds=[\"b1\"]\\n'\n", encoding="utf-8")
        plan = td / "scripts/build/plan.sh"
        plan.write_text(
            "#!/usr/bin/env bash\n"
            "printf 'plan argc=%s args=%s\\n' \"$#\" \"$*\" >>\"$FAKE_LOG\"\n"
            "if [[ \"${FAKE_PLAN_EMPTY:-}\" == 1 ]]; then printf 'builds=[]\\n'; else printf 'builds=[\"b2\"]\\n'; fi\n",
            encoding="utf-8")
        fakebin = td / "fakebin"
        fakebin.mkdir()
        git = fakebin / "git"
        git.write_text("#!/usr/bin/env bash\nprintf '%s\\n' '1111111111111111111111111111111111111111'\n",
                       encoding="utf-8")
        for f in (changed, plan, git):
            f.chmod(0o755)
        plan_run = at(plan_step, "run")
        plan_env_t = at(plan_step, "env")
        for label, ctx, extra, want_builds, want_any, want_log in [
            ("schedule", build_ctx("schedule"), {},
             '["b1"]', "true", ["changed argc=0 args="]),
            ("manual", build_ctx("workflow_dispatch", build="b1", publish=True), {},
             '["b2"]', "true", ["plan argc=2 args=b1 main"]),
            ("manual empty", build_ctx("workflow_dispatch", build="", publish=True),
             {"FAKE_PLAN_EMPTY": "1"}, '[""]', "false", ["plan argc=2 args= main"]),
        ]:
            outfile = td / f"build-out-{label.replace(' ', '-')}"
            logfile = td / f"build-log-{label.replace(' ', '-')}"
            outfile.write_text("", encoding="utf-8")
            logfile.write_text("", encoding="utf-8")
            env_extra = {
                "WANT": eval_env(plan_env_t["WANT"], ctx),
                "CHANNEL": eval_env(plan_env_t["CHANNEL"], ctx),
                "ONLY_CHANGED": eval_env(plan_env_t["ONLY_CHANGED"], ctx),
                "GITHUB_OUTPUT": str(outfile),
                "FAKE_LOG": str(logfile),
                "PATH": f"{fakebin}:{os.environ['PATH']}",
            }
            env_extra.update(extra)
            result = run_step_script(plan_run, td, env_extra)
            if result.returncode != 0:
                bad.append(f"build Plan shell {label}: exit {result.returncode}: {result.stderr.strip()}")
                continue
            outputs = parse_github_output(outfile)
            check(f"build Plan shell {label}: builds", outputs.get("builds"), want_builds)
            check(f"build Plan shell {label}: any", outputs.get("any"), want_any)
            check(f"build Plan shell {label}: called script", logfile.read_text(encoding="utf-8").splitlines(), want_log)

    with tempfile.TemporaryDirectory() as tmp:
        td = pathlib.Path(tmp)
        # sealed.yml Promote step: an input build passes the build, empty passes nothing.
        (td / "scripts/release").mkdir(parents=True)
        promote = td / "scripts/release/promote.sh"
        promote.write_text(
            "#!/usr/bin/env bash\n"
            "printf 'argc=%s args=%s\\n' \"$#\" \"$*\" >>\"$FAKE_LOG\"\n", encoding="utf-8")
        promote.chmod(0o755)
        promote_run = at(find_step(sealed, "promote", name="Promote"), "run")
        for label, inputs, want_log in [
            ("no input", {}, ["argc=0 args="]),
            ("empty input", {"build": ""}, ["argc=0 args="]),
            ("build input", {"build": "b1"}, ["argc=1 args=b1"]),
        ]:
            outfile = td / f"sealed-log-{label.replace(' ', '-')}"
            outfile.write_text("", encoding="utf-8")
            env_extra = {
                "BUILD": eval_env(sealed_build_t, {"inputs": inputs}),
                "FAKE_LOG": str(outfile),
            }
            result = run_step_script(promote_run, td, env_extra)
            if result.returncode != 0:
                bad.append(f"sealed Promote shell {label}: exit {result.returncode}: {result.stderr.strip()}")
                continue
            check(f"sealed Promote shell {label}", outfile.read_text(encoding="utf-8").splitlines(), want_log)

    with tempfile.TemporaryDirectory() as tmp:
        td = pathlib.Path(tmp)
        # pages.yml Decide step: event and has_pages pick assemble and deploy.
        (td / "scripts/pages").mkdir(parents=True)
        (td / "scripts/pages/page.jq").write_text("x", encoding="utf-8")
        (td / "scripts/lib").mkdir(parents=True)
        (td / "scripts/lib/common.sh").write_text("x", encoding="utf-8")
        (td / ".github/workflows").mkdir(parents=True)
        (td / ".github/workflows/pages.yml").write_text("x", encoding="utf-8")
        (td / "builds/b1").mkdir(parents=True)
        (td / "builds/b1/build.conf").write_text("DEVICE=dev\n", encoding="utf-8")
        (td / "devices/dev").mkdir(parents=True)
        (td / "devices/dev/device.conf").write_text("DEVICE=dev\n", encoding="utf-8")
        (td / "index.json").write_text("{}", encoding="utf-8")
        inputs_files = (
            [td / "index.json"]
            + sorted((td / "scripts/pages").glob("*"))
            + sorted((td / "scripts/lib").glob("*"))
            + [td / ".github/workflows/pages.yml"]
            + sorted((td / "builds").glob("*/build.conf"))
            + sorted((td / "devices").glob("*/device.conf"))
        )
        inputs_hash = hashlib.sha256(
            b"".join(path.read_bytes() for path in inputs_files)).hexdigest()
        fakebin = td / "fakebin"
        fakebin.mkdir()
        gh = fakebin / "gh"
        gh.write_text("#!/usr/bin/env bash\nprintf '%s\\n' \"${FAKE_HAS_PAGES:-true}\"\n",
                      encoding="utf-8")
        curl = fakebin / "curl"
        curl.write_text(
            "#!/usr/bin/env bash\n"
            "if [[ \"${FAKE_CURL_FAIL:-}\" == 1 ]]; then exit 22; fi\n"
            "printf '%s' \"${FAKE_CURL_OUTPUT:-}\"\n", encoding="utf-8")
        gh.chmod(0o755)
        curl.chmod(0o755)
        decide_run = at(find_step(pg, "site", step_id="decide"), "run")
        for label, event_name, has_pages, curl_output, curl_fail, want_assemble, want_deploy in [
            ("pull_request", "pull_request", "true", inputs_hash, "", "true", "false"),
            ("push", "push", "true", inputs_hash, "", "true", "true"),
            ("workflow_dispatch", "workflow_dispatch", "true", inputs_hash, "", "true", "true"),
            ("schedule unchanged", "schedule", "true", inputs_hash, "", "false", "false"),
            ("workflow_run unchanged", "workflow_run", "true", inputs_hash, "", "false", "false"),
            ("schedule changed", "schedule", "true", "other", "", "true", "true"),
            ("workflow_run curl fails", "workflow_run", "true", "", "1", "true", "true"),
            ("schedule pages off", "schedule", "false", inputs_hash, "", "true", "false"),
        ]:
            outfile = td / f"pages-out-{label.replace(' ', '-')}"
            outfile.write_text("", encoding="utf-8")
            env_extra = {
                "GITHUB_EVENT_NAME": event_name,
                "GITHUB_REPOSITORY": "o/r",
                "SITE_URL": "https://s/x",
                "GITHUB_RUN_ID": "1",
                "GITHUB_OUTPUT": str(outfile),
                "FAKE_HAS_PAGES": has_pages,
                "FAKE_CURL_OUTPUT": curl_output,
                "FAKE_CURL_FAIL": curl_fail,
                "PATH": f"{fakebin}:{os.environ['PATH']}",
            }
            result = run_step_script(decide_run, td, env_extra)
            if result.returncode != 0:
                bad.append(f"pages Decide shell {label}: exit {result.returncode}: {result.stderr.strip()}")
                continue
            outputs = parse_github_output(outfile)
            check(f"pages Decide shell {label}: assemble", outputs.get("assemble"), want_assemble)
            check(f"pages Decide shell {label}: deploy", outputs.get("deploy"), want_deploy)
            check(f"pages Decide shell {label}: inputs", outputs.get("inputs"), inputs_hash)

    if bad:
        print("\n".join(bad))
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(run_tests())
    except Exception as exc:
        print(f"error: {type(exc).__name__}: {exc}")
        sys.exit(1)
PY
)"; then
  ok "workflows: expressions decide the conditions"
else
  ng "workflows: expressions decide the conditions" "$out"
fi

# --- the real builds compose ------------------------------------------
for b in "$SRC"/builds/*/; do
  b="$(basename "$b")"; [[ "$b" == _* ]] && continue
  if out="$("$SRC/scripts/build/compose.sh" "$b" 2>&1 >/dev/null)"; then ok "builds/$b composes"; else ng "builds/$b composes" "$out"; fi
done

echo "passed $pass, failed $fail"
((fail == 0))
