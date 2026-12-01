# 要求充足マップ — 007-nav-new-session-prompt

engine: native(superpowers TDD)

> 1 日以内の小機能のため、vf-pipeline の「小さく回す場合」に従って articulate・harness・trace を省いた。retro はこのファイルの末尾に短く残す。

| 要求 | 実装箇所 | 検証 |
|---|---|---|
| REQ-007-001 | lib/nav/nav-actions.sh `handle_project_key`(Enter で `new_session_prompt` を呼ぶ)、lib/nav/nav-newprompt.sh `new_session_prompt` `_newp_footer`、lib/nav/nav-render.sh(入力欄の行をフッターに表示する) | test_acceptance_007.bats |
| REQ-007-002 | lib/nav/nav-actions.sh `new_session_in_project`(指示があれば `TOWER_START_DETACH=1`)、lib/common.sh `start_claude_session`(既存の切り離し起動) | test_acceptance_007.bats |
| REQ-007-003 | lib/nav/nav-newprompt.sh `_newp_write`、scripts/session-add.sh `--prompt-file`(`<id>.prompt` へ移す)、lib/common.sh `start_claude_session`(既存の最初の指示の受け渡し) | test_acceptance_007.bats |
| REQ-007-004 | lib/nav/nav-actions.sh `new_session_in_project`(指示があれば選択を動かさない) | test_acceptance_007.bats |
| REQ-007-005 | lib/nav/nav-newprompt.sh `new_session_prompt`(Esc・空の Backspace) | test_acceptance_007.bats |
| REQ-007-006 | lib/nav/nav-newprompt.sh `new_session_prompt`(空の Enter)→ 従来の `new_session_in_project` | test_acceptance_007.bats |
| REQ-007-007 | lib/nav/nav-actions.sh `_project_dir_usable`(入力欄を開く前に確かめる) | test_acceptance_007.bats |
| REQ-007-008 | lib/nav/nav-newprompt.sh `new_session_prompt`(改行の直後に入力が続けば空白として扱う) | test_acceptance_007.bats |

## 振り返り

- 起動待ちの時間を測る受入シナリオは、bats の中で直接測ると DEBUG トラップの負荷で 10 秒を超えた。`bash -c` の中で測るように変えた。切り離し起動を無効にすると 7.7 秒かかって失敗することを確かめた。
- REQ-007-008 は、PR 前の tower-reviewer の指摘で加えた。複数行を貼り付けると、2 行目以降が一覧のキー入力として読み取られる。カーソルはプロジェクト行に残るため、別のセッションが起動しうる。`:` の入力欄にも同じ欠陥があるため、別の issue にした。
- 既存の部品(`tower open --prompt` の最初の指示の受け渡しと、`r` の切り離し起動)を組み合わせるだけで済んだ。新しく作ったのは入力欄だけである。
