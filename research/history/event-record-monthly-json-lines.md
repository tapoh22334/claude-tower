---
id: event-record-monthly-json-lines
kind: decision
scope: design
title: 出来事の記録は、月ごとのファイルに 1 行 1 件で追記し、状態の語彙は Tower のものにする
parent: session-state-history-build
date: 2026-12-23
decided_by: session
reversibility: hard
based_on: [session-state-history-owner-firm, session-state-history-owner-tentative]
sources: [https://github.com/tapoh22334/claude-tower/issues/242]
---
1 行は、版の番号・時刻・Tower のセッションの id・出来事・情報源を持つ。項目を足しても版の番号は変えず、読む側は知らない項目を無視する。項目の意味を変えるときだけ、版の番号を上げる。1 行は 512 バイト以下にし、1 回の書き込みで追記する。ほかの処理の行と混ざらない。

状態は、Tower の attention の語彙(working・background・needs_reply・needs_approval)で書く。指示文・応答・完了の要約・セッションの名前は書かない。24 か月より古い月のファイルは、新しい月のファイルを作るときに削除する。

受け口は、Tower のセッションを環境変数で知る。Tower が、tmux のセッションを作るときに設定する。/clear で Claude の会話の id が変わっても、同じセッションとして続く。

完了の印を付けた行は、既に印があるセッションへの付け直しにも書き、付け直しであることを行に書く。tower.log の行と 1 対 1 で対応させ、数える側が付け直しを除けるようにするためである。

捨てた案は 4 つある。項目の順を固定したタブ区切りは、項目を足すと古い行と列の数が変わる。SQLite は実行時の依存が増える。セッションごとのファイルは、一覧から外したあとの扱いが要る。既存の tower.log は、人が読むための書式であり、書式を約束していない。

読む側が既にあるため、項目の名前と意味は戻しにくい。
