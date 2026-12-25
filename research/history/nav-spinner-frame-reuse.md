---
id: nav-spinner-frame-reuse
kind: decision
title: Navigator は、スピナーだけが変わる tick で前の画面を再利用する
themes: [session-list]
date: 2026-12-16
scope: design
decided_by: session
reversibility: easy
based_on: [list-freshness-may-lag]
sources: [https://github.com/tapoh22334/claude-tower/issues/226]
activity: implementation
---
Navigator の常駐のループは、0.25 秒ごとの tick のたびに、一覧の画面の全体を組み立て直していた(1 回 約 10 ms)。変わるのはスピナーの 1 文字だけである。
ループ自身の CPU は 1 コアの約 13% で、作り直しの処理とほぼ同じ大きさだった。

refresh 以外の tick では、前の画面を再利用する。スピナーの文字だけを差し替え、出力する。画面にスピナーがなければ、何も出力しない。
再利用するのは、選択・focus・端末の大きさ・Tab・検索・一覧の行などが、前の画面を組み立てたときと同じ場合だけである。キーのあとと、一覧を読み込み直したあとは、必ず組み立て直す。
隔離した Navigator で 30 秒ずつ 3 回測ると、ループ自身の CPU は中央値で 166 から 77 tick になった。

スピナーの回る速さを遅くする案は、見た目が変わるため採らなかった。スピナーの位置だけを書き換える案は、行の位置と桁を管理する必要があり、画面と状態が食い違う不具合を招きやすいため採らなかった。
既知の制限として、題に点字のスピナーの文字を含む行では、その文字も回る。
