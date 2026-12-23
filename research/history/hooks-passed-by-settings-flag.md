---
id: hooks-passed-by-settings-flag
kind: decision
scope: design
title: フックは、Tower が起動のコマンドに足す設定のファイルで渡し、道具ごとのフックは使わない
parent: session-state-history-build
date: 2026-12-23
decided_by: session
reversibility: easy
based_on: [session-state-history-owner-firm, session-state-history-owner-tentative, groups-owner-firm]
sources: [https://github.com/tapoh22334/claude-tower/issues/242, "https://github.com/tapoh22334/claude-tower/issues/242#issuecomment-7976836449"]
---
Tower は、受け口を呼ぶ設定のファイルを自分の置き場に作り、claude を起動するコマンドに `--settings` で足す。試作で、この方法のフックは利用者のフックに追加され、その claude のプロセスにだけ適用されることを確かめた。プログラムが claude でないとき、利用者の指定に `--settings` があるとき、利用者がフックを無効にしたときは、コマンドを変えず、画面から判定する。

捨てた案は 2 つある。利用者の設定のファイルにフックを書く案は、Bash だけでは編集できず、Tower の外の claude と、セッションの中から起動された claude でもフックが動く。プラグインとして配る案は、導入の手順が増え、全部の claude でフックが動く点が同じである。

使うフックは、起動・指示の受け取り・応答の終わり・中断・承認の表示・終了の 6 つである。道具の呼び出しの前後のフックは使わない。道具ごとに受け口が起動すると、セッションの作業を遅らせるためである。その代わり、承認のあとに作業へ戻ったことは受け口では分からず、承認待ちの間は画面から判定する。

受け口は、何が起きても何も出力せず、0 で終わる。フックの名前は、設定のファイルの中で Tower の出来事の名前に置き換え、受け口と記録は Claude Code のフックの名前を持たない。本人の本決め(Tower を Claude Code に依存させない)は、グループと役割についての発言である。状態を検出する入力にフックを使うことには及ばないと読み、依存する箇所を、設定のファイルを作る 1 か所に限った。
