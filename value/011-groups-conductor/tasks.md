# 作業記録 — 011-groups-conductor

| 作業 | 要求 | 成果 |
|---|---|---|
| グループの記録と CLI | REQ-011-001〜009 | lib/groups.sh、scripts/group.sh、scripts/session-list.sh |
| 開始するときの所属 | REQ-011-010〜012 | scripts/session-open.sh、session-add.sh、project-new.sh |
| 完了の知らせ | REQ-011-013〜017 | lib/group-notices.sh、scripts/group-deliver.sh、session-done.sh、session-send.sh |
| グループ単位の並べ方 | REQ-011-018〜024, 029, 030 | lib/nav/nav-groups.sh と、nav-*.sh の呼び出し |
| MCP | REQ-011-025 | mcp-server/tower_mcp.py、tower-mcp.service |
| 文書 | REQ-011-026 | README.md、skills/tower/SKILL.md、tower.sh の help、ヘルプの画面 |
| スキル(dotfiles) | REQ-011-027, 028 | conductor(新規)、safe-close、full-auto |
| レビューの指摘の修正 | REQ-011-015, 016, 018, 029, 030 | tests/test_group_notices.bats、tests/test_nav_groups.bats、screen-review.md |
