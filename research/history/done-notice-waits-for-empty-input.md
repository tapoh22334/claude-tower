---
id: done-notice-waits-for-empty-input
kind: decision
title: 完了の知らせは、指揮者が休眠中・確認中・入力中・完了の間は送らずに保存する
parent: groups-conductor-build
scope: design
date: 2026-12-22
decided_by: session
based_on: [groups-owner-tentative]
reversibility: easy
sources: [value/011-groups-conductor/requirements.md]
---
Tower は、指揮者の端末に文を貼り付けて Enter を押すことで知らせる。利用者の書きかけの文があると、つながって送信される。確認の画面では回答になる。完了の指揮者に送ると、利用者がまだ読んでいない要約の印が外れる。

そのため、知らせをグループごとのファイルに保存し、切り離した 1 つのプロセスが、受け取れるようになってから送る。捨てた案は、すぐに送って失敗したら諦める案である。完了を逃すため採らない。
