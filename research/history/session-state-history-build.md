---
id: session-state-history-build
kind: question
form: goal
title: フックの受け口・出来事の記録・記録を先に使う判定が Tower で動いている
themes: [session-state-detection]
means_for: session-state-history
activity: implementation
status: active
date: 2026-12-23
sources: [https://github.com/tapoh22334/claude-tower/issues/242]
---
受け口が Claude Code のフックから状態の変わり目を受け取り、出来事の記録に追記する。`tower done` と、一覧から外す処理も、同じ記録に追記する。attention の判定は、フックの記録を先に使う。受入の試験がすべて通り、完了と削除の行数が同じ期間の tower.log と一致すれば、達成とする。
