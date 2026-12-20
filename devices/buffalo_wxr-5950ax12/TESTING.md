# WXR-5950AX12 の検証

- ソースツリー: ppe-nss フォーク(`builds/buffalo_wxr-5950ax12-router/pins-main.json`)。
- イメージの上限: 40 MiB(OpenWrt の区画 64 MiB のうち使えるのは 56 MiB 弱。そこから空き 16 MiB を引く)。CI が sysupgrade イメージの大きさで確かめる。
- 書き込み: sysupgrade のみ(factory イメージは無い)。書き込み・再起動は所有者の同意のもと、現地で手動で行う。
- 戻し方: 旧イメージと TFTP での復旧を手元に用意してから書き込む。

## 毎回の確認

- `post-upgrade-check.sh` の 31 項目を元にした ppe-nss 向けの確認(作成中)。
- 10GbE のリンク速度とオフロード: 毎回測るが合否の条件にはしない。
- guest の client isolation・DFS・mDNS。
- VPN(WireGuard と Tailscale)。

## 記録

日付付きで追記する。
