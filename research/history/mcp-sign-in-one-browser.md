---
id: mcp-sign-in-one-browser
kind: decision
title: MCP サーバーの認証を同意したブラウザに関連付ける処理を、fastmcp を更新せずに Tower の側に置く
date: 2026-12-23
scope: design
decided_by: session
reversibility: easy
based_on: []
sources: [https://github.com/tapoh22334/claude-tower/issues/244, https://github.com/advisories/GHSA-rww4-4w9c-7733]
means_for: mcp-sign-in-owner-release
---
fastmcp 2.14 は、GitHub から戻ってきたブラウザが、同意したブラウザと同じかを確かめない。公開済みの脆弱性 CVE-2026-27124 である。
修正は fastmcp 3.2.0 にある。Tower は、`GitHubProvider` を継承したクラスで、同意の送信と GitHub からの戻りを cookie と照合する。

採用しなかった案は、fastmcp を 3.2.0 以上に更新する案である。大きな版の更新で、認証のほかの動作も変わりうるため、修正を早く反映できない。
fastmcp を 3 系に更新するときは、この処理が不要になるかを確かめる。

同意は記憶せず、認証のたびに画面で確かめる。記憶すると、同意の画面を省いた認証を、同意したブラウザに関連付けられないためである。
認証の安全性に関わり、捨てた案が再び候補になるため記録する。
