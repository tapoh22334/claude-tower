---
id: session-state-history
kind: question
form: goal
title: セッションの状態の変わり目と、完了・削除が、あとから数えられる形で残っている
themes: [session-usage-visibility]
activity: strategy
status: active
date: 2026-12-23
sources: [https://github.com/tapoh22334/claude-tower/issues/242]
---
本人の言葉(2026-12-23、音声)から写す。

> Tower のセッションが有効に活用されているかをモニタリングしたい。並行に走っているセッション数、1 セッションの長さなど。
> 状態を読むときに画面の中身を見て判定している今の作りについて「そこも改善したい」「フックでいいよね」。

Tower は状態を、呼ばれるたびに画面と transcript から判定し、履歴を残していない。状態の変わり目・入力の送信元・完了・削除を、時刻つきで追記する。数える処理と表示は、Tower の外に置く。

打ち切りの条件は、導入の 4 週間後に、記録を読む利用者がいないことである。そのときは、フックを既定で渡さない設定に変えるかを、理由とともに報告する。
