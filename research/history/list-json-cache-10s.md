---
id: list-json-cache-10s
kind: decision
title: tower list --json の結果を共有する時間を 3 秒から 10 秒にする
themes: [session-list]
date: 2026-12-16
scope: design
decided_by: session
reversibility: easy
based_on: [list-freshness-may-lag, list-json-shared-cache]
sources: [https://github.com/tapoh22334/claude-tower/issues/226, list-json-shared-cache]
activity: implementation
---
Aquarium は、`tower list --json` の応答から 1.5 秒の間隔で次を呼ぶ。結果を共有する時間が 3 秒では、約 2 回に 1 回は一覧を作り直していた。
作り直し 1 回の CPU 時間は約 2.5 秒で、Aquarium の分は 4 コアの 8.3% だった(2026-12-16、55 セッション)。共有する時間を 10 秒にした
(`CLAUDE_TOWER_LIST_JSON_TTL`)。Navigator の定期的な作り直しの間隔(nav-rebuild-gap-10s)と同じ値である。

遅れるのは、登録の変更を伴わない状態の変化(作業中から返事待ちへ、など)が、Aquarium と MCP の list_sessions に表示されるまでの時間である。
この時間は最大で約 7 秒長くなる。登録の変更があれば、これまでどおりすぐに作り直す。MCP の wait_for_session は `--id` を付けて呼ぶので、キャッシュを使わず、遅れない。

Aquarium の取得の間隔を延ばす案は、Aquarium のリポジトリの変更になり、MCP の list_sessions には適用されないため採らなかった。利用者に見える振る舞い(一覧の遅れ)を変えるため記録する。
