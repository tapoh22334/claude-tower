# 完了のセッションの停止 — 実装の対応表

feature-id: 013-stop-done-sessions

「受入」は tests/test_acceptance_013.bats である。実装箇所に書いた関数は、特に記載がなければ tmux-plugin/lib/stop-done.sh にある。

| 要求 | 実装箇所 | 検証 |
|---|---|---|
| REQ-013-001 | `stop_done_queue`・`session_stop`、scripts/stop-watch.sh、scripts/session-done.sh | 受入 |
| REQ-013-002 | `_session_stop_locked`(登録・完了の印・会話に触れない)、`nav_row_tab_for`(lib/nav/nav-tabs.sh) | 受入 |
| REQ-013-003 | `_stop_check_live`・`_turn_timer_shown` | 受入 |
| REQ-013-004 | `_stop_check_live`・`_mode_line_counts_work`・`_proc_tree_set`、scripts/session-hook.sh の `pending` | 受入 |
| REQ-013-005 | `_stop_check_live`(`needs_approval`) | 受入 |
| REQ-013-006 | `_pending_read`・`transcript_schedules_set` | 受入 |
| REQ-013-007 | `transcript_schedules_set`(lib/transcript-schedules.sh) | 受入 |
| REQ-013-008 | `_stop_check_live`(接続中の端末・入力欄) | 受入 |
| REQ-013-009 | `_stop_check_live`(画面・会話の記録・ディレクトリ・プロセス) | 受入 |
| REQ-013-010 | `STOP_REOPENED_QUIET` | 受入 |
| REQ-013-011 | scripts/stop-watch.sh(一覧を取得できなければ、記録を残して終わる) | 受入 |
| REQ-013-012 | `done_card_line_set`・`done_card_key_set`(scripts/navigator-view.sh)、scripts/session-list.sh の `held`、`confirm_delete_selected`(lib/nav/nav-actions.sh)、`_done`(mcp-server/tower_mcp.py) | 受入、pytest |
| REQ-013-013 | `_session_stop_locked` の `session_event stopped` | 受入 |
| REQ-013-014 | `session_open_begin`、`open_selected`(lib/nav/nav-actions.sh) | 受入 |
| REQ-013-015 | `session_start_for_send`・`_resume_question_set`、scripts/session-send.sh | 受入 |
| REQ-013-016 | `session_start_for_send`・`session_has_input`、scripts/session-send.sh | 受入 |
| REQ-013-017 | scripts/session-send.sh | 受入 |
| REQ-013-018 | `session_lock`・`session_touch` | 受入 |
| REQ-013-019 | `start_under_cursor`(lib/nav/nav-start.sh)、`--not-done`(scripts/session-list.sh)、`restore_sessions`(mcp-server/tower_mcp.py) | 受入、pytest |
| REQ-013-020 | `group_conductor_back`・`_conductor_free`(既存) | 受入 |
| REQ-013-021 | scripts/session-stop.sh | 受入 |
| REQ-013-022 | scripts/session-stop.sh の `--dry-run` | 受入 |
| REQ-013-023 | scripts/session-stop.sh | 受入 |
| REQ-013-024 | scripts/stop-watch.sh(記録にあるものだけを見る) | 受入 |
| REQ-013-025 | `stop_done_enabled` | 受入 |
