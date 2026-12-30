---
id: stop-done-owner-tentative
kind: decision
title: 完了の印が付いたセッションのプロセスを Tower が止め、完了のまま一覧に残す
parent: stop-done-sessions
date: 2026-12-31
decided_by: requester
commitment: tentative
sources: [https://github.com/tapoh22334/claude-tower/issues/271]
---
音声の会話で本人が了承し、会話の Claude が文章にまとめた依頼から写す。見てから覆してよい。

> 完了の印が付いたら Tower がそのセッションの Claude のプロセスを止める。一覧には完了のまま残す。
> 止めたあとも要約を読める。Enter か新しい指示の送信で、会話の続きから再開する。
> 返事の途中や、裏の処理が動いている間は止めず、終わってから止める。
> 指揮のセッションが止まっていても、子の完了の知らせを失わない。
> セッションの中だけで動く予約や見張りは、止めると消える。残っているものは止めずに知らせる。
