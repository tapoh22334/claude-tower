# トレーサビリティ報告 — 013-stop-done-sessions

> この文書は `generate-trace.py` の生成物。**手で編集しない。**
> 直したくなったら元の ID かスクリプトを直す。

- 要求 25 件 / ユーザフロー 5 件 / シナリオ 24 件
- 実行結果: 20261231-020708
- 穴: **0 件**

## 追跡表

| 要求 | 型 | 由来 | UF | シナリオ | 実装 | 結果 |
|---|---|---|---|---|---|---|
| REQ-013-001 | Event-driven | VH-001 / UF-013-001 | UF-013-001 | 1 | `stop_done_queue`・`session_stop`、scrip… | 通過 |
| REQ-013-002 | Ubiquitous | VH-001, VH-002 / UF-013-001 | UF-013-001 | 1 | `_session_stop_locked`(登録・完了の印・会話に触れない… | 通過 |
| REQ-013-003 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 1 | `_stop_check_live`・`_turn_timer_shown`… | 通過 |
| REQ-013-004 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 1 | `_stop_check_live`・`_mode_line_counts_… | 通過 |
| REQ-013-005 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 1 | `_stop_check_live`(`needs_approval`) 受入 | 通過 |
| REQ-013-006 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 2 | `_pending_read`・`transcript_schedules_… | 通過 |
| REQ-013-007 | Optional | VH-002 / UF-013-004 | UF-013-004 | 1 | `transcript_schedules_set`(lib/transcr… | 通過 |
| REQ-013-008 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 1 | `_stop_check_live`(接続中の端末・入力欄) 受入 | 通過 |
| REQ-013-009 | Unwanted | VH-002 / UF-013-002 | UF-013-002 | 1 | `_stop_check_live`(画面・会話の記録・ディレクトリ・プロセ… | 通過 |
| REQ-013-010 | State-driven | VH-002 / UF-013-003 | UF-013-003 | 1 | `STOP_REOPENED_QUIET` 受入 | 通過 |
| REQ-013-011 | Unwanted | VH-002 / UF-013-002 | UF-013-002 | 1 | scripts/stop-watch.sh(一覧を取得できなければ、記録を残… | 通過 |
| REQ-013-012 | State-driven | VH-002 / UF-013-002 | UF-013-002 | 2 | `done_card_line_set`・`done_card_key_se… | 通過 |
| REQ-013-013 | Event-driven | VH-001 / UF-013-001 | UF-013-001 | 1 | `_session_stop_locked` の `session_even… | 通過 |
| REQ-013-014 | Event-driven | VH-002 / UF-013-003 | UF-013-003 | 1 | `session_open_begin`、`open_selected`(l… | 通過 |
| REQ-013-015 | Event-driven | VH-002 / UF-013-003 | UF-013-003 | 2 | `session_start_for_send`・`_resume_ques… | 通過 |
| REQ-013-016 | Unwanted | VH-002 / UF-013-003 | UF-013-003 | 1 | `session_start_for_send`・`session_has_… | 通過 |
| REQ-013-017 | Unwanted | VH-002 / UF-013-003 | UF-013-003 | 1 | scripts/session-send.sh 受入 | 通過 |
| REQ-013-018 | Unwanted | VH-002 / UF-013-003 | UF-013-003 | 1 | `session_lock`・`session_touch` 受入 | 通過 |
| REQ-013-019 | Event-driven | VH-001 / UF-013-003 | UF-013-003 | 2 | `start_under_cursor`(lib/nav/nav-start… | 通過 |
| REQ-013-020 | State-driven | VH-002 / UF-013-005 | UF-013-005 | 1 | `group_conductor_back`・`_conductor_fre… | 通過 |
| REQ-013-021 | Event-driven | VH-001 / UF-013-004 | UF-013-004 | 1 | scripts/session-stop.sh 受入 | 通過 |
| REQ-013-022 | Event-driven | VH-002 / UF-013-004 | UF-013-004 | 1 | scripts/session-stop.sh の `--dry-run` … | 通過 |
| REQ-013-023 | Unwanted | VH-002 / UF-013-004 | UF-013-004 | 1 | scripts/session-stop.sh 受入 | 通過 |
| REQ-013-024 | Ubiquitous | VH-002 / UF-013-004 | UF-013-004 | 1 | scripts/stop-watch.sh(記録にあるものだけを見る) 受入 | 通過 |
| REQ-013-025 | Optional | VH-002 / UF-013-004 | UF-013-004 | 1 | `stop_done_enabled` 受入 | 通過 |

## 穴

なし。全要求が UF・シナリオ・実装・実行結果まで繋がっている。

## 中核フローの要求

中核 19 件中 **19 件が通過**。
