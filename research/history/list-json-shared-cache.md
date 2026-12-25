---
id: list-json-shared-cache
kind: decision
title: tower list --json の結果を 3 秒間共有し、登録の変更で破棄する
themes: [session-list]
date: 2026-12-15
scope: design
decided_by: session
reversibility: easy
based_on: [list-freshness-may-lag]
sources: [https://github.com/tapoh22334/claude-tower/pull/221, https://github.com/tapoh22334/claude-tower/issues/170]
activity: implementation
---
Aquarium と MCP サーバーが、それぞれ数秒おきに同じ一覧を作っていた。1 回に約 4 秒の CPU 時間がかかるため、引数なしの `tower list --json` の結果をファイルに保存し、作成を終えてから 3 秒間はそれを返す(`CLAUDE_TOWER_LIST_JSON_TTL`)。2 回目以降の呼び出しの CPU 時間は約 0.05 秒になる。

- 登録(metadata のディレクトリ)が作成の開始より後に変わっていれば使わない。セッションを追加する・削除する・名前を変えた直後の一覧は、常に新しい。
- ソケットと metadata の場所が違う呼び出しには返さない。手動で実行する検証の一覧が、利用者が使う一覧に混ざらないためである。
- `--state`・`--done`・`--id` と `--long` は、毎回作る。

採らなかった案は二つある。一つは、常駐するプロセスが一覧を保持し続ける案で、#207(https://github.com/tapoh22334/claude-tower/issues/207)のイベント配信がこれに当たる。もう一つは、キャッシュを使わず、作成を速くするだけの案である。前者は実装の規模が大きい。後者だけでは、呼び出す側が増えるたびに負荷が比例して増える。利用者に見える振る舞い(一覧が最大 3 秒古くなる)を変えるため記録する。
