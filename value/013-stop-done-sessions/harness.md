# 完了のセッションの停止 — 品質の担保

feature-id: 013-stop-done-sessions

## 検知したい欠陥

| ID | 欠陥 | 実績 | 検知 |
|---|---|---|---|
| D1 | 作業中のセッションを止める | 新しい種類 | 止めない条件ごとの受入シナリオ。判定できないときに止めないことの試験 |
| D2 | 監視プロセスが、呼び出し元のファイル記述子を保持して呼び出し元を待たせる | #194・#239 | `tower done` が `$(...)` の中ですぐに戻ることの試験 |
| D3 | 違う tmux を読み、動いているセッションを「いない」と判定する | #247 | 接続できないときに、停止の対象の記録が残ることの試験 |
| D4 | 模擬の Claude では通り、本物では動かない | #194・#264 | 実際の Claude での停止と再開 |
| D5 | 動いている会話を 2 つのプロセスが書く | #176 | プロセスの終了を待ち、停止の完了とする |
| D6 | 停止と送信・再開が重なり、文を失う | 新しい種類 | 排他の受入シナリオ |
| D7 | 画面と記録が食い違う | #41 ほか | カードの描き直しの試験、tower-reviewer |

## ゲート

| ゲート | 位置 | 守る要素 | 防ぐ欠陥 |
|---|---|---|---|
| lint-requirements・check-coverage・generate-trace | 要求・受入・追跡 | 全部 | 漏れ |
| bats(tests/test_acceptance_013.bats) | 受入 | core・supporting | D1〜D3・D5〜D7 |
| 既存の bats・tests/integration・tests/e2e | 受入 | 既存の動き | 回帰 |
| pytest(mcp-server) | 受入 | supporting | 回帰 |
| shellcheck | CI | 全部 | 引用の誤り |
| 実際の Claude での 1 回 | PR の前と deploy | core | D4 |

## レビュー

- 使う: tower-reviewer(tmux-plugin/)、反証役(作業を失う経路だけを探す)、design-lenses の画面の段
- 使わない: architecture-reviewer(部品の構成は group-deliver と同じである)、document-reviewer(README への追記だけである)

## 構築層への要求

- 判定できないことは、止めない理由として扱う。
- 監視プロセスは、停止の対象の記録にあるセッションだけを見る。一覧からは探さない。
- 監視プロセスは 1 つだけにする。一覧とカードの描画の中では判定しない。カードは、記録された理由を読むだけにする。
- `kill-session` の対象は `=<id>` で指定する。省略形の id で別のセッションを止めないためである。
- 試験は `CLAUDE_TOWER_STOP_DONE=0` を既定にし、この機能の試験だけが有効にする。

## 模擬実装に置き換えた外部依存

| 依存 | 模擬 | 本物で試す手順 |
|---|---|---|
| Claude Code の画面・フック・プロセス | `tests/fixtures/fake-claude-idle.sh` | 隔離したソケットと metadata で `tower open` を実行し、`tower done` で印を付ける。止まること、`tower send` で会話が続くことを確かめる |
| Tower の MCP サービスの環境 | — | サービスと同じ PATH で `tower done` を実行し、監視プロセスが同じ tmux に接続することを確かめる |

2026-12-31 に、実際の Claude Code 2.1.358 で次を観測した。

- 応答の終わりのフックに `background_tasks` と `session_crons` が入る。どちらも、ないときは空の配列である。
- tmux のセッションを終了すると、Claude のプロセスは約 2 秒で終わる。
- `--resume` で会話が続く。CronCreate の予約も復元される。止まっている間は実行されない。

確かめていない範囲がある。「要約から再開するか」の確認は、大きい会話の写しで再開しても表示されなかった。
文言は、Claude Code の実行ファイルに含まれる文字列に合わせた。
