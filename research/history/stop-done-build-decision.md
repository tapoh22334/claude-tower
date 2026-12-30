---
id: stop-done-build-decision
kind: decision
title: 完了のセッションを止める機能を、休眠と再開の仕組みの上に作る
parent: stop-done-sessions
date: 2026-12-31
decided_by: session
based_on: [stop-done-owner-tentative]
opens: [stop-done-sessions-build]
sources: [https://github.com/tapoh22334/claude-tower/issues/271, value/013-stop-done-sessions/orient.md]
---
2026-12-31 の測定で、完了のセッション 60 本のプロセスがすべて動いており、メモリを合計 9,193 MB 使っていた。休眠と再開の仕組みは既にある。

捨てた案は 3 つである。早く一覧から外すと、要約を読む前に消える。手で終了すると、操作が毎日増える。セッション自身が終了すると、応答の途中で切れる。
