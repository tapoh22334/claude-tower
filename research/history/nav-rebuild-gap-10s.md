---
id: nav-rebuild-gap-10s
kind: decision
title: Navigator の定期的な作り直しの間隔を 5 秒から 10 秒にする
themes: [session-list]
date: 2026-12-15
scope: design
decided_by: session
reversibility: easy
based_on: [list-freshness-may-lag]
sources: [https://github.com/tapoh22334/claude-tower/pull/221, https://github.com/tapoh22334/claude-tower/issues/170#issuecomment-7723198496]
activity: implementation
---
作り直しのループを 120 秒模擬した。CPU 使用率は、間隔 5 秒で 4 コアの 11.3%、15 秒で 6.5% だった。その中間の 10 秒にした(`TOWER_REBUILD_MIN_GAP`)。稼働中の Navigator は、変更前の 21.0% から 8.3% になった。この 8.3% には、作成の処理を軽量化した効果も含まれる。

キー操作で発生する作り直しは、間隔を待たずにすぐ実行し、楽観的な表示も変えていない。そのため、操作への応答は変わらない。遅れるのは、ほかのセッションの状態の変化(作業中から返事待ちへ、など)が一覧に表示されるまでの時間だけで、最大で 5 秒長くなる。

5 秒のまま据え置く案は、作成を軽量化したあとも Navigator が 4 コアの約 11% を使うため、採らなかった。15 秒にする案は、状態の変化の表示が最大 10 秒遅れるため、採らなかった。利用者に見える振る舞いを変えるため記録する。
