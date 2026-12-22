# 要求充足マップ — 011-groups-conductor

engine: native(受入シナリオを先に書き、変更前の main で 26 件すべてが失敗することを確かめた)

検証の欄の cli は tests/test_acceptance_011_cli.bats、nav は tests/test_acceptance_011_nav.bats、cycle.tsv は acceptance/cycle.tsv を指す。

| 要求 | 実装箇所 | 検証 |
|---|---|---|
| REQ-011-001 | `group_create`(lib/groups.sh)、scripts/group.sh `new` | cli |
| REQ-011-002 | `group_resolve`・`_session_set`・引数の検査 | cli |
| REQ-011-003 | scripts/group.sh `list_groups` | cli |
| REQ-011-004 | `group_join`・`group_leave`、`_session_named` | cli |
| REQ-011-005 | `group_set_conductor` | cli |
| REQ-011-006 | `group_join`・`group_leave`・`groups_load` の検査、セッションの削除 | cli |
| REQ-011-007 | `group_rename`・`group_remove` | cli |
| REQ-011-008 | `_with_groups_lock` | cli |
| REQ-011-009 | scripts/session-list.sh | cli |
| REQ-011-010 | scripts/session-open.sh・project-new.sh の `--group`・`--conductor` | cli |
| REQ-011-011 | 同じ箇所の、指揮者の中で開始したときの既定と `--no-group` | cli |
| REQ-011-012 | セッションとディレクトリを作る前のグループの確認 | cli |
| REQ-011-013 | `group_notice_done`・`_notice_text_set`(lib/group-notices.sh) | cli、cycle.tsv |
| REQ-011-014 | `group_notice_done` の条件 | cli |
| REQ-011-015 | `_conductor_free`・`pane_input_empty` | cli、tests/test_group_notices.bats |
| REQ-011-016 | scripts/group-deliver.sh、`group_conductor_back` | cli |
| REQ-011-017 | `group_notices_start`(`setsid` で切り離す) | cli |
| REQ-011-018 | `nav_view_toggle`・`nav_apply_view`(lib/nav/nav-groups.sh) | nav |
| REQ-011-019 | `_lay_out_groups` | nav |
| REQ-011-020 | `_group_heading`、見出しの行の id | nav |
| REQ-011-021 | `_row_group_args` | nav |
| REQ-011-022 | `handle_group_key`・`remove_group_row` | nav |
| REQ-011-023 | `_group_heading`・`_group_session_row`・`_nav_view_note` | nav、tests/test_nav_groups.bats |
| REQ-011-024 | `nav_apply_view` のグループがないときの枝 | nav |
| REQ-011-025 | `list_groups` などと `start_session`(mcp-server/tower_mcp.py) | mcp-server/tests/test_tower_mcp.py |
| REQ-011-026 | tower.sh の help、`show_help`、README.md、skills/tower/SKILL.md | cli |
| REQ-011-027 | dotfiles の conductor スキル | cycle.tsv(本物の Claude での実行) |
| REQ-011-028 | dotfiles の safe-close・full-auto | cycle.tsv |
| REQ-011-029 | `_scroll_window` | nav、tests/test_nav_groups.bats |
| REQ-011-030 | `group_unsent_set`・`_group_heading` | nav |
