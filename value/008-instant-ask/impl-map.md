# 要求充足マップ — 008-instant-ask

engine: native(受入シナリオを先に書き、実装後に変異を入れてシナリオが失敗することを確かめた)

> 1 日以内の小機能のため、vf-pipeline の「小さく回す場合」に従って articulate・harness・trace を省いた。振り返りはこのファイルの末尾に短く残す。

| 要求 | 実装箇所 | 検証 |
|---|---|---|
| REQ-008-001 | scripts/ask.sh `cmd_start`(記録を作り、ask-exec.sh を `setsid` で切り離して起動する)、scripts/tower.sh(`ask` を ask.sh に渡す) | test_acceptance_008.bats |
| REQ-008-002 | scripts/ask-exec.sh(`cd` してから `claude -p`、質問は標準入力) | test_acceptance_008.bats |
| REQ-008-003 | scripts/ask-exec.sh `args`(`--permission-mode dontAsk`・`--tools`・`--allowedTools`・`--no-session-persistence`・`--setting-sources ""`・`disableAllHooks`・`--strict-mcp-config`) | test_acceptance_008.bats、実機の確認(下記) |
| REQ-008-004 | scripts/ask-exec.sh(結果の解析と `answer`・`status` の書き込み、`stream.jsonl` の削除)、scripts/ask.sh `cmd_show` | test_acceptance_008.bats |
| REQ-008-005 | scripts/ask-exec.sh(監視用のサブシェル、`timed_out` の印、途中の本文の取り出し) | test_acceptance_008.bats、実機の確認 |
| REQ-008-006 | scripts/ask-exec.sh(`permission_denials` を `denied` に書く)、scripts/ask.sh `cmd_show` | test_acceptance_008.bats、実機の確認 |
| REQ-008-007 | scripts/ask-exec.sh(失敗の判定)、lib/ask.sh `ask_state`(状態がなくプロセスもない記録を failed とする) | test_acceptance_008.bats |
| REQ-008-008 | mcp-server/tower_mcp.py `ask_project`・`wait_for_ask`・`_ask_wait` | test_tower_mcp.py |
| REQ-008-009 | scripts/ask.sh `cmd_list`、lib/ask.sh `ask_prune` | test_acceptance_008.bats |
| REQ-008-010 | scripts/ask-exec.sh(`CLAUDECODE`・`CLAUDE_CODE_*`・`TMUX` などを除いてから起動する) | test_acceptance_008.bats |
| REQ-008-011 | scripts/ask.sh `cmd_start`(引数の検査) | test_acceptance_008.bats |

## 実機の確認(2026-12-07、Claude Code 2.1.337)

偽の claude だけでは、本物の振る舞いと食い違う判定を作るおそれがある(006 の振り返り)。そのため、本物の claude で次を確かめた。

- 質問に 14 秒で答え、状態は `ok` になった。記録には問いと答えだけが残った。
- `~/.claude/projects/` に会話記録は作られなかった。
- `touch hello.txt` の実行を求めると、Bash は拒否された。拒否は `Denied:` に並んだ。
- Write での書き込みを求めると、Claude は Write を持たないため実行せずに拒否した。状態は `ok` である。
- 設定ファイルで `Bash(touch:*)` を許可し、SessionStart の hook を置いたディレクトリで `touch` を求めた。設定ファイルを読み込ませる前の版では、`touch` が実行され、hook も動いた。`--setting-sources ""` などを足した版では、`touch` は拒否され、hook は動かなかった。
- 上限 25 秒で長い調査を求めると、状態は `timeout` になった。そこまでに書いた 2 文が答えとして返った。claude のプロセスは残らなかった。

## 振り返り

- PR 前の tower-reviewer が、読み取り専用の制限の穴を見つけた。`dontAsk` は、設定ファイルの許可規則も事前の許可として扱う。そのため、対象のディレクトリの `.claude/settings.local.json` に `Bash(gh pr merge:*)` があれば、問い合わせでもマージまで実行できた。hooks も動いた。偽の claude は設定ファイルを読まないため、受入シナリオではこの穴が見えなかった。要求(REQ-008-003)に「設定ファイルによって緩んではならない」を足し、本物の claude で穴が塞がったことを確かめた。
- 同じレビューで、状態の判定の競合、記録ではないディレクトリの削除、時間切れのあとに残る子プロセスも見つかった。どれも直し、シナリオを足した。

- bats の `! cmd` は、テストの途中に書くと失敗しても検査にならない。変異を入れた確認で、環境変数のシナリオが成功することから見つけた。`run` と終了コードの比較に書き換えた。
- `:` の仕組み(一回の `claude -p`、確認を自動で拒否する設定、記録のディレクトリ)をほぼそのまま使えた。新しく作ったのは、時間の上限・会話記録を残さない設定・MCP のツールである。
