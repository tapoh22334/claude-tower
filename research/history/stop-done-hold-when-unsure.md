---
id: stop-done-hold-when-unsure
kind: decision
title: 止めてよいと確かめられたセッションだけを止め、判定できなければ動かし続けて理由を示す
parent: stop-done-sessions-build
date: 2026-12-31
decided_by: session
scope: design
based_on: [stop-done-owner-tentative]
sources: [value/013-stop-done-sessions/requirements.md, value/013-stop-done-sessions/orient.md]
---
応答の状態・バックグラウンドの処理・予約は、応答の終わりのフックの記録で判定する。入力欄の未送信の文と、答えを待つ確認は、フックが知らせないため画面で判定する。フックの記録がない既存のセッションでは、予約を会話の記録の呼び出しから判定する。

捨てた案は、時間だけで止める案と、完了の印のあるものをすべて見て止める案である。前者は予約とバックグラウンドの処理を失う。後者は、更新した直後に既存のセッションがまとめて止まり、1 本で確かめる手順を実行できない。
