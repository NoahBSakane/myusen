# The page of the Pages site, from the list releases.sh made.
# Args: $site (its URL), $now (UTC time), $css. Every value goes through @html.
# SPDX-License-Identifier: MIT

def jst: fromdateiso8601 + 9 * 3600 | strftime("%Y-%m-%d %H:%M");
def day: fromdateiso8601 + 9 * 3600 | strftime("%Y-%m-%d");
def short: .[0:10];
def mib: (. / 1048576 * 10 | round) / 10;
def repo_url: rtrimstr(".git");
def about: {
  sealed: "main で 7 日たった版。本番の実機に入れるのはこれだけ",
  main: "本流。実機で確かめる前の版を含む",
  lab: "試験中。先行の取り込みを試す版で、動かないことがある"}[.];
def kernel_version: split("~")[0];

def commit($repo; $sha):
  @html "<a href=\"\($repo | repo_url)/commit/\($sha)\"><code>\($sha | short)</code></a>";

def release:
  "<dl>",
  @html "<dt>ビルド</dt><dd><a href=\"\(.url)\">\(.published | jst)</a>(日本時間)</dd>",
  @html "<dt>カーネル</dt><dd>\(.kernel | kernel_version)</dd>",
  "<dt>ソース</dt><dd>" + (@html "\(.tree.name) ") + commit(.tree.repo; .tree.sha) + (@html "(\(.tree.commit_time[0:10]))") + "</dd>",
  "<dt>ビルダー</dt><dd>" + commit("https://github.com/\(.builder.repo)"; .builder.sha) + "</dd>",
  (if .image.url then
    (@html "<dt>イメージ</dt><dd><a href=\"\(.image.url)\">\(.image.name)</a>(\(.image.size_mib) MiB)"),
    (@html "<br><small>SHA-256 <code class=\"hash\">\(.image.sha256)</code></small></dd>")
   else empty end),
  (if .initramfs then
    (@html "<dt>試験起動用</dt><dd><a href=\"\(.initramfs.url)\">\(.initramfs.name)</a>(\(.initramfs.size | mib) MiB)</dd>") else empty end),
  "</dl>",
  (if .feed.on_pages then
    "<p>カーネルモジュールを足す(この版が入ったルーターの上で):</p>",
    (@html "<pre><code>apk add --repository \($site)/feeds/\(.tag)/packages.adb kmod-名前</code></pre>"),
    (@html "<p><small><a href=\"feeds/\(.tag)/index.json\">入っているパッケージの一覧</a>、<a href=\"\(.feed.url)\">まとめて取る(tar.zst)</a></small></p>")
   elif .feed then
    (@html "<p><small>カーネルモジュールは<a href=\"\(.feed.url)\">まとめたもの(tar.zst)</a>だけ。</small></p>")
   else empty end);

def older:
  if length > 1 then
    "<details><summary>前の版(\(length - 1))</summary>",
    (.[1:][] | "<div class=\"old\">", release, "</div>"),
    "</details>"
  else empty end;

"<!DOCTYPE html>",
"<html lang=\"ja\">",
"<head>",
"<meta charset=\"utf-8\">",
"<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
"<meta name=\"color-scheme\" content=\"light dark\">",
"<title>myusen のイメージ</title>",
"<style>\n\($css)</style>",
"</head>",
"<body>",
"<header>",
"<h1>myusen のイメージ</h1>",
"<p>Buffalo のルーター向け OpenWrt を機種・役割ごとに組んだもの。ソースと組み方は <a href=\"https://github.com/NoahBSakane/myusen\">myusen</a>。</p>",
"<p><strong>無保証・自己責任。</strong>問い合わせへの対応は気分次第。</p>",
"</header>",
"<main>",
"<section>",
"<h2>今の版</h2>",
"<div class=\"scroll\"><table>",
"<thead><tr><th scope=\"col\">ビルド</th><th scope=\"col\">sealed</th><th scope=\"col\">main</th><th scope=\"col\">lab</th></tr></thead>",
"<tbody>",
(.builds[]
 | (@html "<tr><th scope=\"row\"><a href=\"#\(.build)\">\(.build)</a></th>")
   + ([.channels.sealed, .channels.main, .channels.lab]
      | map(if .[0] then @html "<td>\(.[0].published | day)<br><small>\(.[0].kernel | kernel_version)</small></td>"
            else "<td class=\"none\">なし</td>" end) | add)
   + "</tr>"),
"</tbody>",
"</table></div>",
"<ul>",
(("sealed", "main", "lab") | @html "<li><strong>\(.)</strong>: \(about)</li>"),
"</ul>",
"</section>",
(.builds[]
 | (@html "<section id=\"\(.build)\">"),
   (@html "<h2>\(.title)</h2>"),
   (@html "<p>\(.role)<br><small><code>\(.build)</code>、<a href=\"https://github.com/NoahBSakane/myusen/blob/main/devices/\(.device)/TESTING.md\">実機での確認</a></small></p>"),
   (if .note != "" then @html "<p class=\"note\">\(.note)</p>" else empty end),
   (.channels | to_entries[] | select(.value | length > 0)
    | (@html "<article class=\"\(.key)\"><h3>\(.key)</h3>"),
      (.value[0] | release),
      (.value | older),
      "</article>"),
   "</section>"),
"</main>",
"<footer>",
(@html "<p>\($now | jst)(日本時間)に作成。同じ内容の <a href=\"index.json\">index.json</a>。イメージに入る Qualcomm のバイナリのライセンス文と、GPL のソースの SHA は、各版の Releases にある。</p>"),
"</footer>",
"</body>",
"</html>"
