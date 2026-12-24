---
id: nav-idle-rebuild-60s
kind: decision
title: Navigator に端末が接続していない間は、定期的な作り直しを 60 秒に 1 回にする
themes: [session-list]
date: 2026-12-16
scope: design
decided_by: session
reversibility: easy
based_on: [list-freshness-may-lag, nav-rebuild-gap-10s]
sources: [https://github.com/tapoh22334/claude-tower/issues/226, nav-rebuild-gap-10s]
activity: implementation
---
Navigator に端末が接続していない間は、誰も一覧を見ていない。それでも 10 秒ごとに一覧を作り直し、CPU を使っていた。
接続している端末がない間は、定期的な作り直しの間隔を 60 秒にする(`CLAUDE_TOWER_NAV_IDLE_GAP`)。端末が接続したら、次の refresh の tick で、間隔を待たずに作り直す。

作り直しを止める案は、レビューで採らなかった。作り直しは、/clear したセッションの会話 id の記録(record_live_id)も兼ねるため、止めると、pane が消えたあとの再開で /clear より前の会話に戻る。
止めずに間隔を延ばせば、記録の遅れは最大 60 秒にとどまる。操作による作り直しは、これまでどおりすぐに実行する。
