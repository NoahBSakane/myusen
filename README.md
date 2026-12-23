# myusen

OpenWrt のイメージを機種・役割ごとに組み立てるビルダー。新しいカーネル・ドライバ・NSS・パッケージを、関門を通した上でなるべく早く取り込むことを目指す。設計は [DESIGN.md](DESIGN.md)。

無保証・自己責任。問い合わせへの対応は気分次第。

## 対象

| ビルド | 機種 | ソースツリー |
| --- | --- | --- |
| `buffalo_wxr-5950ax12-router` | Buffalo WXR-5950AX12(qualcommax/ipq807x) | ppe-nss フォーク(NSS Wi-Fi オフロード、PPE、カーネル 7.x) |
| `buffalo_wxr-1900dhp-wired_router` | Buffalo WXR-1900DHP(bcm53xx/generic、有線専用) | OpenWrt main |
| `buffalo_wxr-1900dhp2-wired_router` | Buffalo WXR-1900DHP2(bcm53xx/generic、有線専用) | OpenWrt main(DHP2 の機種定義は試作) |
| `buffalo_wzr-1750dhp-wired_router` | Buffalo WZR-1750DHP(bcm53xx/generic、有線専用) | OpenWrt main |
| `buffalo_wzr-1750dhp2-wired_router` | Buffalo WZR-1750DHP2(bcm53xx/generic、有線専用) | OpenWrt main(DHP2 の機種定義は試作) |

イメージは sysupgrade 用だけ。WXR-1900DHP2 と WZR-1750DHP2 の機種定義は実機での確認前の試作。

## 構成

```text
features/<機能>/      config 断片(config)、パッケージ指定(packages.txt)、overlay(files/)、パッチ(patches/)
devices/<機種>/       ターゲット・ソースツリー・イメージの上限(device.conf)、機種の config、TESTING.md
builds/<機種>-<役割>/ 使う機能の並び(build.conf)と入力の SHA(pins-main.json、lab は pins-lab.json)
ledger/               先行取り込みの台帳(ledger.yaml)
scripts/              ビルド・確認・台帳のスクリプト
```

- packages.txt: 1 行に 1 パッケージ。`name` はイメージに組み込み(`=y`)、`name=m` は APK だけ作る(測ってから決めるもの)。
- 機能どうしで同じシンボルに違う値を指定すると、合成の時点で止まる。defconfig が要求を落とした場合も止まる。
- 入力(ソースツリーと全 feed)はコミット SHA で固定する。

## ビルド

GitHub Actions の `Build` を手動で起動する(入力 `build` を空にすると全部)。毎日 03:00 JST の定期実行では、入力の指紋(`build-inputs.json`)が最新の main リリースと変わったビルドだけを組む。指紋は解決済みの pins、使う feature・device のファイルと実行権限、イメージの中身に効くスクリプトとワークフローから作る(`scripts/build/fingerprint.sh`)。成果物は pre-release に付く: sysupgrade イメージ、initramfs イメージ、manifest、sha256sums、pins-used.json、image-report.json、freshness.json、build-inputs.json、kmod フィード(`kmod-feed.tar.zst`)、バイナリのライセンス文。

同じリポジトリの下書きでない pull request がビルド入力(`features/`・`devices/`・`builds/`・ビルド用スクリプト)を変えると、`PR Build` が影響するビルドをリリースせずに組み、同じコミットで `Checks` も通ったら承認なしで main に入れ、影響するビルドを main 向けに起動する(`scripts/build/affected.sh`、`scripts/pr/merge.sh`)。マージコミットは作らず、組んだコミットまで main を早送りするので、PR は main の先端に載せておく。自動マージの対象になる PR が main より遅れていれば、組まずに失敗する。ワークフローを変える PR は組むだけで、入れるのは手で行う。どのビルドにも影響しない PR(文書や lab の pins だけなど)は自動マージしない。

`GITHUB_TOKEN` で作った PR でも `pull_request` の実行は作られるが、承認待ち(`conclusion` が `action_required`)で止まり、動かない(`PR Build` 自身の `pull_request` の実行も残る)。そのため `PR Build` は PR 番号を入力にした `workflow_dispatch` でも起動できる。この経路では API で PR を引き(`scripts/pr/resolve.sh`)、開いていて下書きでなく、同じリポジトリの枝で main 向けであることを確かめ、その head のコミットを組む。`Checks` は PR の枝で起動し、組んだコミットと同じコミットでの成功を待つ(枝が先へ進んでいたら合わずに失敗する。承認待ちの実行は除く)。閉じた PR・下書き・fork・main 向けでない PR・別リポジトリの base は起動を拒否し、ワークフローを変える PR は自動マージしない。

手元では、pins-main.json の SHA で OpenWrt ツリーを取り出してから:

```sh
scripts/build/prepare.sh buffalo_wxr-5950ax12-router /path/to/openwrt
scripts/check/config.sh /path/to/openwrt/.myusen/requested.tsv /path/to/openwrt/.config
make -C /path/to/openwrt -j"$(nproc)"
scripts/check/image.sh buffalo_wxr-5950ax12-router /path/to/openwrt
```

`Compare` ワークフローは、あるビルドの最新イメージと上流ビルダーの同じ機種のイメージを比べる(サイズ、カーネルの版、パッケージの差、初回起動スクリプト)。

## 配布

今の版は一覧ページで選べる: https://noahbsakane.github.io/myusen/

| チャンネル | 置き場 | 残す版 |
| --- | --- | --- |
| sealed | このリポジトリの Releases | 3 |
| main | このリポジトリの pre-release | 3 世代 + 14 日未満のもの |
| lab(試験中) | https://github.com/NoahBSakane/umusen の Releases | 3 |

`Sealed` ワークフローが毎日 03:30 JST に、各ビルドの main リリースのうち添付に `build-inputs.json` があり、公開から 7 日以上たち、公開後に Issue が立っていない最新のものを選び、成果物をそのまま(再ビルドせず)sealed リリースにコピーする。開いたままの Issue がある間は、その Issue より後に出た版も含めて、どのビルドも昇格を止める。公開後に立った Issue は、閉じていてもそのリリースの昇格を止める。PR、見張りが立てた Issue(`github-actions[bot]`)、`enhancement` または `question` ラベルの付いた Issue は数えない。タグは元の `<build>-main-<stamp>-<runid>` の `main` を `sealed` に替えたもので、同じ日の実行を繰り返しても二重に作らない。1 つのビルドが昇格できなくても、ほかのビルドは進む。main が 3 世代を超えて残ることがあるのは、昇格する前に候補が消えないようにするため。実機の検証結果は記録の形式が決まるまで自動判定に入れていない。

`Pages` ワークフローが、両方の Releases から一覧ページと kmod フィードを組み立てて GitHub Pages に出す。動くのは `Build` と `Sealed` の後と、毎日 1 回(どれも、変化が無ければ何もしない)。Pages は 1 GB までなので、フィードは各チャンネルの最新の版から順に、入る分だけ載せる。載らない分は Releases の `kmod-feed.tar.zst` にある。

カーネルモジュールは、ルーターの上で、入っている版のフィードを指定して足す(コマンドは一覧ページにある)。

lab は `builds/<機種>-<役割>/pins-lab.json` があるビルドだけ。`umusen` がこのリポジトリの `Build` を呼び出して組み、自分の Releases に置く。lab のイメージは固定の署名鍵を使わず、ビルドごとの鍵で署名する。

## 上流の監視

`Watch` ワークフローが毎日、固定した各ツリー・feed と上流ビルダー・カーネルの版を上流の先端と比べ、変わったパスを S(セキュリティ)/B(当方に効く修正)/R(挙動要確認)/N(他機種のみ)に分けて 1 つの Issue にまとめる。S と OpenWrt のセキュリティ勧告は非公開の宛先にだけ出す。宛先の非公開リポジトリが `watch-private.yml` を呼べば、そのリポジトリ自身のトークンで自分の Issue に書く(個人のトークンは要らない)。公開側の `Watch` から変数 `WATCH_PRIVATE_REPO` と secret `WATCH_PRIVATE_TOKEN` で送ることもできる。台帳の行は、上流に入ったこと(PR のマージ、パッチの逆適用)が分かれば自動で閉じる。

各ビルドの `pins-main.json` が指すツリーと feed の先端が進んでいれば、`builds/<名前>/pins-main.json` の SHA を更新する PR を `watch/pins` 枝から 1 つ作り、`PR Build` を `workflow_dispatch` で起動する。共有ファイル(`builds/_shared/*.json`)で定義した feed は共有ファイルの SHA を更新し、ビルドの `pins-main.json` で同じ名前の feed を差し替えている場合はビルド側だけを更新する。枝は main の先端から切り、main の先端の pins を基準に、変わった SHA の値だけを書き換えて作る。`watch/pins` 枝から開いた PR が既にあるときは、main か上流の先端が進んでいれば枝を main の先端から作り直して force push し、PR の本文を更新して同じ PR 番号で `PR Build` を起動し直す。作り直した中身が開いている PR の head と同じなら、何も push せず起動もしない。main の先端が既に上流の先端の pins になっていて、開いている PR の head と中身が違うときは、PR にコメントを付けずに閉じて `watch/pins` 枝を消し、何も起動しない。開いている PR の無い枝が残っていれば main から作り直す。

## 再配布に条件があるバイナリ

次の Qualcomm のバイナリはこのリポジトリに含めず、ビルド時に取り込み元から取得する。イメージに入るものは、ライセンス文を各リリースの `binary-licenses.tar.zst` に添付する。

- NSS ファームウェア(nss-packages の `nss-firmware`)
- ath11k の Wi-Fi ファームウェア(IPQ8074)
- 機種ごとの Wi-Fi 較正データ(`ipq-wifi-buffalo_wxr-5950ax12`)

## ライセンス

- 自作のスクリプトと設定: MIT([LICENSE](LICENSE))。
- パッチと、上流から写した overlay: GPL-2.0([LICENSES/GPL-2.0](LICENSES/GPL-2.0))。写した元は各ディレクトリの `SOURCE` やパッチの見出しに書く。

## 謝辞

- [OpenWrt](https://openwrt.org/)
- Julius Bairaktaris さんの [openwrt-ppe-nss](https://github.com/JuliusBairaktaris/openwrt-ppe-nss)、[nss-packages](https://github.com/JuliusBairaktaris/nss-packages)、[Qualcommax_NSS_Builder](https://github.com/JuliusBairaktaris/Qualcommax_NSS_Builder)、[luci](https://github.com/JuliusBairaktaris/luci) の luci-app-ppe-qos
