---
id: input-sender-by-mark-and-prefix
kind: decision
scope: design
title: 入力の送信元は、指示文の先頭と、送る側が残す印で、本人・ほかのセッション・自動の 3 つに分ける
parent: session-state-history-build
date: 2026-12-23
decided_by: session
reversibility: easy
based_on: [session-state-history-owner-tentative]
sources: [https://github.com/tapoh22334/claude-tower/issues/242, "https://github.com/tapoh22334/claude-tower/issues/242#issuecomment-7976836449"]
---
フックの入力には、送信元を示す項目がない。受け口は、指示文の先頭が自動の入力の印(バックグラウンドの作業の終了、サブエージェントの報告)であれば自動とする。そうでなければ、送る側が残した印を読む。印がなければ、本人が画面に入力したものとする。

印は、`tower send`・最初の指示つきの `tower open`・グループの完了の知らせが、指示を確定する直前に書く。呼び出しが Claude Code のプロセスか Tower のセッションの中からであれば「ほかのセッション」、そうでなければ「本人」とする。環境変数で上書きできる。Navigator のクイック指示は本人の指示を中継するため、本人と指定する。完了の知らせは、ほかのセッションと指定する。

Tower のセッションの外からの `tower send`(端末、MCP を経た音声の助手)は、本人に数える。助手は、本人の指示を中継している。MCP のサーバーは呼び出し元を区別できないため、Claude Code のセッションが MCP を通して送った分も本人になる。これは既知の限界である。

捨てた案は 2 つある。指示文を送った文面と照合する案は、文面を残すことになる。印を送信ごとのファイルにして古い順に使う案は、確定されなかった印が次の本人の入力に使われる。

cron と予約の入力に、自動と判定できる印があるかは確かめていない。印がなければ、本人に数えられる。
