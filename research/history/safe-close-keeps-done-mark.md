---
id: safe-close-keeps-done-mark
kind: decision
title: 完了の印のあるセッションに届いた /safe-close では、印を解除しない
themes: [session-state-detection]
date: 2026-12-17
scope: design
decided_by: session
reversibility: easy
based_on: []
sources: [https://github.com/tapoh22334/claude-tower/issues/232, https://github.com/tapoh22334/claude-tower/issues/233]
activity: implementation
---
完了の印(#186)は、印のあとにセッションへ届いた入力を新しい作業とみなし、解除する。full-auto のセッションは safe-close を自分で実行し、印を付ける。
そのあとで利用者が `/safe-close` を送ると、印が解除されていた。2 回目の safe-close は残る作業がないと判断し、印を付け直さない。一度も開いていない
セッションの記号は、新規作成の ✚ に戻った。ローカルの会話の記録では、印が解除された 4 件のすべてが、この経路だった(2026-12-17)。

`/safe-close` はセッションを閉じる依頼であり、新しい作業ではない。そのため、会話の記録の判定(`session_done_refresh`)と `tower send` の両方で、
`/safe-close` では印を残す。引数つきの `/safe-close` も同じに扱う。safe-close の引数は、閉じる範囲(チケット単位など)を指定するためである。
ほかのコマンドと通常の入力では、これまでどおり印を解除する。

採らなかった案は、safe-close のスキルに「残る作業がなくても印を付け直す」と書く案である。スキルを読まない経路(`tower send` で送るだけの場合など)には
適用されないため、Tower の判定を直した。残る懸念は、`/safe-close` の処理の間も ✔ を表示するため、処理中の確認に一覧から気づけないことである。#233 で調べる。
