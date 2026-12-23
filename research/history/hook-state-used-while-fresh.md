---
id: hook-state-used-while-fresh
kind: decision
scope: design
title: attention の判定は、フックの記録が新しい間だけそれを使い、条件から外れたら画面から判定する
parent: session-state-history-build
date: 2026-12-23
decided_by: session
reversibility: easy
based_on: [session-state-history-owner-tentative]
sources: [https://github.com/tapoh22334/claude-tower/issues/242]
---
フックの記録が実際とずれる場合が 2 つある。Claude が終了を知らせずに止まった場合と、受け口が呼ばれなかった場合である。ずれた記録を使い続けると、作業中のセッションの数が増えたままになる。

フックの記録を使う条件を、状態ごとに決めた。作業中は、画面が作業中を示しているか、記録か transcript の更新から 600 秒以内である間。返事待ちは、記録のあとに transcript が更新されていない間。バックグラウンドは、それに加えて記録から 600 秒以内である間。承認待ちは、常に画面から判定する。承認されたことを示すフックがないためである。条件から外れたら、今までと同じに画面と transcript から判定する。次のフックが記録を上書きすると、再び記録を使う。

transcript の更新時刻は、一覧の組み立てが既に持っている。判定のために、行ごとの外部コマンドは増えない。読み取りの経路は、記録を書き換えない。

捨てた案は 3 つある。記録があれば常に使う案は、ずれが直らない。一定の時間より古い記録を一律に使わない案は、1 回の応答が 1 時間を超えるセッションで、作業中の大半が画面の判定になる。道具ごとのフックで、Claude が動いていることを記録する案は、セッションの作業を遅らせる。
