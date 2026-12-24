---
id: list-projects-scope
kind: decision
title: MCP の list_projects は、名前で始められるプロジェクトを、Navigator と同じ数え方で返す
themes: [app-connector-server]
date: 2026-12-22
scope: design
decided_by: session
reversibility: easy
based_on: []
sources: [https://github.com/tapoh22334/claude-tower/issues/235, https://github.com/tapoh22334/claude-tower/pull/236]
activity: implementation
---
音声の会話では、`start_session` に渡すプロジェクトの名前を確かめる方法がなかった(2026-12-22 本人報告)。そこで、`list_projects` を MCP に足し、
一覧の範囲を `tower project list` に定めた。範囲は、Navigator に登録したプロジェクト、`~/working` の直下、Tower のセッションのプロジェクトである。
`start_session` が名前で受け取るのはこの範囲である。返した `project` を渡せば 1 回で始まる。

`~/working` の直下の linked worktree は、リポジトリ本体の 1 件にまとめた。直下の 78 件の多くが worktree で、読み上げに向かないためである。
セッションの数は、Navigator と同じく `session_project_dir` で数える。最初に採用したパスの前方一致は、レビューで 2 つの誤りが見つかった。
worktree のセッションを `playground-wt` に数えたことと、登録した `~/working` にすべてのセッションを数えたことである。

採用しなかった案は、`find_sessions` のディレクトリで代える案と、`ask_project` に `ls` をさせる案である。前者は、セッションのないプロジェクトを返さない。
後者は数十秒かかる。また、返した名前を解決できる保証がない。残る懸念は、一覧が 60 件を超えることである。読み上げでは `query` で絞る前提にしている。
