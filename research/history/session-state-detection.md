---
id: session-state-detection
kind: theme
title: セッションの状態の判定と記録
activity: implementation
status: active
date: 2026-12-24
sources: ["https://github.com/tapoh22334/claude-tower/pull/257"]
---
含むもの:状態の変わり目の受け口と出来事の記録、状態の判定に何を使うか、入力の送信元の区別、完了の印を付ける・解除する条件。
含めないもの:完了を指揮者に知らせる処理(「グループの記録と完了の知らせ」に入れる)。判定の結果を一覧に出す間隔(「セッションの一覧の作成と表示」に入れる)。
