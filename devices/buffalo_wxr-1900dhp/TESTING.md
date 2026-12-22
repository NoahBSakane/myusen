# WXR-1900DHP の検証

- ソースツリー: 本家 OpenWrt main(`builds/buffalo_wxr-1900dhp-wired_router/pins-main.json`)。機種定義は本家の `buffalo_wxr-1900dhp` をそのまま使う。
- 有線専用(WXR-1900DHP2 と同じ役割)。無線のドライバ・ファームウェア・wpad は入れない。
- イメージの上限: 未定。内部 NAND 128 MiB のうち使える量を実機で確かめてから、そこから空き 16 MiB を引いて決める。それまで CI は大きさを記録するだけ。

## 最小チェック(DESIGN §7)

1. 起動(initramfs で試験起動してから書き込む)
2. WAN / LAN の疎通
3. DNS
4. 広告ブロック
5. VPN の出入り
6. 再起動
7. 設定の保持

## 記録

日付付きで追記する。
