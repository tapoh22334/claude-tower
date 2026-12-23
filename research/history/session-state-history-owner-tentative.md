---
id: session-state-history-owner-tentative
kind: decision
title: 状態の変わり目はフックで Tower に知らせて記録し、画面からの判定は予備に残す
parent: session-state-history
date: 2026-12-23
decided_by: requester
commitment: tentative
sources: [https://github.com/tapoh22334/claude-tower/issues/242]
---
セッションの案を、本人がまとめて了承した。見てから覆してよい。依頼から写す。

> 状態の取り方:Claude Code のフックで、状態の変わり目をセッションから Tower に知らせて記録する。画面と transcript からの判定は、フックが届かなかったときの予備に残す。
> 置き場:フックと状態の記録は claude-tower。
> 検証:tower.log の Marked done と Session deleted の時刻と突き合わせる。

セッションの案として示され、本人が個別には決めていないもの:状態の語彙を固定する。入力の送信元(本人・ほかのセッション・自動)を記録する。
