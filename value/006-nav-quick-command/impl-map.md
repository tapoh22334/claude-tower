# 要求充足マップ(O5) — 006-nav-quick-command

engine: native(superpowers TDD)

| 要求 | 実装箇所 | 検証 |
|---|---|---|
| REQ-006-001 | lib/nav/nav-loop.sh(`:` を `quick_prompt` に渡す)、lib/nav/nav-quick.sh `_quick_footer`、lib/nav/nav-render.sh(入力欄の行をフッターに出す) | test_acceptance_006.bats |
| REQ-006-002 | lib/nav/nav-quick.sh `quick_prompt`(Enter)→ lib/quick.sh `quick_start`(setsid で起動し、すぐ戻る) | test_acceptance_006.bats |
| REQ-006-003 | lib/nav/nav-quick.sh `_quick_row_context`、scripts/quick-exec.sh(起動ディレクトリと `--append-system-prompt` の文脈) | test_acceptance_006.bats |
| REQ-006-004 | scripts/quick-exec.sh(`--permission-mode dontAsk`・`--tools`・`--allowedTools` に Tower の CLI だけ) | test_acceptance_006.bats、2026-11-30 の手動確認(書き込みの指示が拒否された) |
| REQ-006-005 | lib/quick.sh `quick_start`(prompt・row・started)、scripts/quick-exec.sh(pid・finished・exit・output・status) | test_acceptance_006.bats |
| REQ-006-006 | scripts/quick-exec.sh(終了コード・`is_error`・`permission_denials`・構造化出力の `done`)、lib/nav/nav-quick.sh `_quick_refresh_notice`、lib/nav/nav-render.sh(通知の行) | test_acceptance_006.bats |
| REQ-006-007 | lib/nav/nav-render.sh(通知は失敗のときだけ) | test_acceptance_006.bats |
| REQ-006-008 | lib/nav/nav-quick.sh `quick_prompt`(`↑`/`↓`)、`_quick_show_pos`、`_quick_tag` | test_acceptance_006.bats |
| REQ-006-009 | lib/quick.sh `quick_view_set`、lib/common.sh `nav_redirect_view`(右ペインのクライアントを外す)、scripts/navigator-view.sh `show_quick_card` | test_acceptance_006.bats |
| REQ-006-010 | lib/nav/nav-quick.sh `_quick_close`、`_quick_show_pos`(位置 -1)、scripts/navigator-view.sh(`last_attached` が変わるので再び attach する) | test_acceptance_006.bats |
| REQ-006-011 | lib/nav/nav-quick.sh `quick_prompt`(開いたときに `quick_mark_seen`) | test_acceptance_006.bats |
| REQ-006-012 | lib/nav/nav-quick.sh `quick_prompt`(入力全体が `q` のときだけ `quit_navigator`) | test_acceptance_006.bats |
| REQ-006-013 | lib/nav/nav-loop.sh、scripts/queue-view.sh、scripts/tail-view.sh、scripts/tile.sh(`q` の分岐と、それだけが使っていた終了の仕組みを削除) | test_acceptance_006.bats、test_queue_view.bats |
| REQ-006-014 | lib/nav/nav-render.sh `show_help`、README.md | test_acceptance_006.bats、test_nav_keys.bats |
| REQ-006-020 | lib/nav/nav-quick.sh `quick_prompt`(Esc・空の Backspace) | test_acceptance_006.bats |
| REQ-006-021 | lib/nav/nav-quick.sh `quick_prompt`(空白だけの Enter) | test_acceptance_006.bats |
| REQ-006-022 | lib/quick.sh `quick_start`(`setsid` で別のセッションにする) | test_acceptance_006.bats |
| REQ-006-023 | lib/quick.sh `quick_state`(status がなく、pid のプロセスもない回は失敗) | test_acceptance_006.bats |
| REQ-006-024 | lib/quick.sh `quick_view_run`(一覧のプロセスが終了していれば無視する)、lib/nav/nav-loop.sh `main_loop`(起動時に削除する) | test_acceptance_006.bats |
| REQ-006-025 | lib/nav/nav-quick.sh(キーをそのまま連結)、scripts/quick-exec.sh(標準入力で渡す) | test_acceptance_006.bats |
| REQ-006-026 | lib/quick.sh `quick_prune` | test_acceptance_006.bats |
