# セッションを始められるプロジェクトの一覧 — 品質の仕組み

feature-id: 010-mcp-list-projects

既存の仕組みをそのまま使う。新しい欠陥の種類は持ち込まない。

## 関門
- bats(`make test`)と mcp-server の pytest。CI の 4 job(Unit・Integration・Docker・ShellCheck)
- PR の前に tower-reviewer(CLAUDE.md の「Review」)
- 受入: `value/010-mcp-list-projects/acceptance/run.sh`

## 構築層への要求
- 一覧の範囲は CLI(`tmux-plugin/scripts/project-list.sh`)が決める。MCP は CLI を呼び、セッションの数を足して並べ替えるだけにする
- `projects.list` は `lib/common.sh` の `list_projects` で読み、ファイルを直接読まない。worktree の行は `project_root_dir` で本体に寄せる
- テストは `CLAUDE_TOWER_METADATA_DIR` と `TOWER_PROJECTS_DIR` を一時ディレクトリに向け、利用者の登録を読まない
- 受入のテストは、CLI を `tests/test_acceptance_010.bats`、MCP を `mcp-server/tests/test_tower_mcp.py` の `test_list_projects_*`・`test_start_session_*registered*` に置く
