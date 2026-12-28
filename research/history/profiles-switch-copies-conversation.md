---
id: profiles-switch-copies-conversation
kind: decision
title: 乗り換えの直後のアカウントの確認には Tower が答え、Code Mode の会話の乗り換えは止める前に断る
parent: provider-profiles
date: 2026-12-28
decided_by: session
based_on: [profiles-owner-firm]
sources: [https://github.com/tapoh22334/claude-tower/issues/264, value/012-provider-profiles/deviations.md]
---
Claude Code 2.1.358 は、開始したときと異なる認証情報で会話を再開すると、確認を表示して停止する。既定の選択肢は終了である。乗り換えは本人の指示であるため、Tower がこの確認に答える。

誤って答えないように、条件を 3 つ設けた。乗り換えのときに 1 回だけ使う印を残す。画面の認証の種類が、移す先と一致するときだけ答える。乗り換え以外で表示された確認には答えない。

Code Mode で開始した会話は、別の接続先では再開できない。会話の記録を書き換えて再開させる案は、Claude Code の制限を回避することになるため棄却した。すべてのセッションで Code Mode を無効にする案は、`claude` プロファイルの起動を変えないという本人の本決めに反するため棄却した。Code Mode を無効にするプロファイルを、本人が選べるようにした。
