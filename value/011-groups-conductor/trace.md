# トレーサビリティ報告 — 011-groups-conductor

> この文書は `generate-trace.py` の生成物。**手で編集しない。**
> 直したくなったら元の ID かスクリプトを直す。

- 要求 30 件 / ユーザフロー 6 件 / シナリオ 31 件
- 実行結果: 20261222-155704
- 穴: **0 件**

## 追跡表

| 要求 | 型 | 由来 | UF | シナリオ | 実装 | 結果 |
|---|---|---|---|---|---|---|
| REQ-011-001 | Event-driven | VH-001 / UF-011-001 | UF-011-001 | 1 | `group_create`(lib/groups.sh)、scripts/… | 通過 |
| REQ-011-002 | Unwanted | VH-001 / UF-011-006 | UF-011-006 | 2 | `group_resolve`・`_session_set`・引数の検査 c… | 通過 |
| REQ-011-003 | Event-driven | VH-001 / UF-011-001 | UF-011-001 | 1 | scripts/group.sh `list_groups` cli | 通過 |
| REQ-011-004 | Event-driven | VH-001 / UF-011-001 | UF-011-001 | 1 | `group_join`・`group_leave`、`_session_n… | 通過 |
| REQ-011-005 | Event-driven | VH-001 / UF-011-001 | UF-011-001 | 1 | `group_set_conductor` cli | 通過 |
| REQ-011-006 | Ubiquitous | VH-001 / UF-011-001 | UF-011-001 | 4 | `group_join`・`group_leave`・`groups_loa… | 通過 |
| REQ-011-007 | Event-driven | VH-001 / UF-011-005 | UF-011-005 | 2 | `group_rename`・`group_remove` cli | 通過 |
| REQ-011-008 | Unwanted | VH-001 / UF-011-006 | UF-011-006 | 1 | `_with_groups_lock` cli | 通過 |
| REQ-011-009 | Event-driven | VH-001 / UF-011-003 | UF-011-003 | 2 | scripts/session-list.sh cli | 通過 |
| REQ-011-010 | Event-driven | VH-001 / UF-011-002 | UF-011-002 | 2 | scripts/session-open.sh・project-new.sh… | 通過 |
| REQ-011-011 | Event-driven | VH-001 / UF-011-002 | UF-011-002 | 1 | 同じ箇所の、指揮者の中で開始したときの既定と `--no-group` cli | 通過 |
| REQ-011-012 | Unwanted | VH-001 / UF-011-002 | UF-011-002 | 2 | セッションとディレクトリを作る前のグループの確認 cli | 通過 |
| REQ-011-013 | Event-driven | VH-002 / UF-011-003 | UF-011-003 | 2 | `group_notice_done`・`_notice_text_set`… | 通過 |
| REQ-011-014 | Unwanted | VH-002 / UF-011-003 | UF-011-003 | 1 | `group_notice_done` の条件 cli | 通過 |
| REQ-011-015 | State-driven | VH-002 / UF-011-004 | UF-011-004 | 2 | `_conductor_free`・`pane_input_empty` c… | 通過 |
| REQ-011-016 | Event-driven | VH-002 / UF-011-004 | UF-011-004 | 2 | scripts/group-deliver.sh、`group_conduc… | 通過 |
| REQ-011-017 | Ubiquitous | VH-002 / UF-011-003 | UF-011-003 | 2 | `group_notices_start`(`setsid` で切り離す) … | 通過 |
| REQ-011-018 | Event-driven | VH-001 / UF-011-003 | UF-011-003 | 2 | `nav_view_toggle`・`nav_apply_view`(lib… | 通過 |
| REQ-011-019 | State-driven | VH-001 / UF-011-003 | UF-011-003 | 2 | `_lay_out_groups` nav | 通過 |
| REQ-011-020 | State-driven | VH-001 / UF-011-003 | UF-011-003 | 3 | `_group_heading`、見出しの行の id nav | 通過 |
| REQ-011-021 | Event-driven | VH-001 / UF-011-002 | UF-011-002 | 1 | `_row_group_args` nav | 通過 |
| REQ-011-022 | Unwanted | VH-001 / UF-011-005 | UF-011-005 | 1 | `handle_group_key`・`remove_group_row` … | 通過 |
| REQ-011-023 | Unwanted | VH-001 / UF-011-003 | UF-011-003 | 1 | `_group_heading`・`_group_session_row`・… | 通過 |
| REQ-011-024 | Ubiquitous | VH-001 / UF-011-006 | UF-011-006 | 1 | `nav_apply_view` のグループがないときの枝 nav | 通過 |
| REQ-011-025 | Event-driven | VH-001 / UF-011-001 | UF-011-001 | 3 | `list_groups` などと `start_session`(mcp-… | 通過 |
| REQ-011-026 | Ubiquitous | VH-001 / UF-011-001 | UF-011-001 | 1 | tower.sh の help、`show_help`、README.md、… | 通過 |
| REQ-011-027 | Ubiquitous | VH-001 / UF-011-002 | UF-011-002 | 1 | dotfiles の conductor スキル cycle.tsv(本物の… | 通過 |
| REQ-011-028 | Ubiquitous | VH-002 / UF-011-003 | UF-011-003 | 1 | dotfiles の safe-close・full-auto cycle.… | 通過 |
| REQ-011-029 | State-driven | VH-001 / UF-011-003 | UF-011-003 | 1 | `_scroll_window` nav、tests/test_nav_gr… | 通過 |
| REQ-011-030 | State-driven | VH-002 / UF-011-004 | UF-011-004 | 1 | `group_unsent_set`・`_group_heading` nav | 通過 |

## 穴

なし。全要求が UF・シナリオ・実装・実行結果まで繋がっている。

## 中核フローの要求

中核 16 件中 **16 件が通過**。
