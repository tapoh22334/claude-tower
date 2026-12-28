# 012-provider-profiles — 実装対応表

各要求 (REQ-012-xxx) を実装した場所と、それを確かめる試験を対応づける。
コミットは次のとおりである。

- `c8c4e98` 定義・起動への適用・保存・乗り換え (Step 1)
- `d8752cf` グループ既定・ask/MCP の profile・一覧と文書 (Step 2 前半)
- `35ed11f` Navigator の p/P/Ctrl-P・見出しの new: (Step 2 後半)
- `c16b9e8` 1 回目のレビューの指摘への対応
- そのあとのコミット:アカウントの確認への回答、Code Mode の会話の拒否、2 回目のレビューの指摘への対応

## プロファイルの定義 (REQ-012-001〜006)

| 要求 | 実装 | 試験 |
|---|---|---|
| 001 `claude` は導入前と同じ | `lib/profiles.sh` `PROFILE_CLAUDE` / `profile_load` / `profile_launch_cmd` | `tests/test_profiles.bats` (launch_cmd が同文字列) |
| 002 各行の変数を設定・`@file:`・空を除く | `lib/profiles.sh` `profile_load`、値を読むのは `scripts/profile-exec.sh` だけ | `tests/test_profiles.bats` / `tests/test_profiles_env.bats` |
| 003 定義の誤りで中止 (値を出さない) | `lib/profiles.sh` `profile_load` (`_profile_secret_suffix`) | `tests/test_profiles.bats` |
| 004 `ANTHROPIC_BASE_URL` は独自の認証が必要 | `lib/profiles.sh` `profile_load`、`scripts/profile-exec.sh` で Claude の認証を unset | `tests/test_profiles.bats` |
| 005 キーの値をどこにも出さない | `scripts/profile-exec.sh` だけが値を読む。`_json_line`/`profile list` は名前と接続先・モデルのみ | `tests/test_profiles_env.bats` (D5 相当) |
| 006 元のプロファイルの変数を引き継がない | `lib/common.sh` `session_tmux` / `_scrub_session_server_env`、`scripts/ask-exec.sh`、`scripts/profile-exec.sh` | `tests/test_profiles_env.bats` (D1) |

## 選び方 (REQ-012-007〜011)

| 要求 | 実装 | 試験 |
|---|---|---|
| 007 `--profile` を `open`/`add`/`project new`/`ask start` で | `scripts/session-open.sh`、`scripts/session-add.sh`、`scripts/project-new.sh`、`scripts/ask.sh` (いずれも `TOWER_PROFILE_WANT`) | `tests/test_profiles.bats` (resolve) / 受入 |
| 008 既定の順 (グループ既定 → 全体既定 → claude、指揮者はグループ既定を除く、ask は全体既定) | `lib/profiles.sh` `profile_resolve_new`、`scripts/ask.sh` は `profile_default` のみ | `tests/test_profiles.bats` |
| 009 `profile default` | `scripts/profile.sh` `_cmd_default` | `tests/test_profiles.bats` |
| 010 `group profile` / `--clear` / グループ削除で記録も消す | `scripts/group.sh` (`profile` 副コマンド)、`lib/profiles.sh` `profile_group_default_*`、`lib/groups.sh` `_group_remove` | `tests/test_profiles.bats` |
| 011 `profile list` | `scripts/profile.sh` `_cmd_list` (`profile_names_set` を共有) | `tests/test_profiles.bats` |

## 保存と再開 (REQ-012-012〜014)

| 要求 | 実装 | 試験 |
|---|---|---|
| 012 休眠の再開は保存したプロファイルで | `lib/common.sh` `restore_session` (保存した `<id>.profile` を読む) | 受入 |
| 013 複製は元のプロファイルを引き継ぐ | `lib/common.sh` `copy_session` | 受入 |
| 014 削除で記録も消す | `lib/common.sh` `delete_metadata` → `profile_clear` | `tests/test_profiles.bats` (profile_save/delete) |

## 乗り換え (REQ-012-015〜018)

| 要求 | 実装 | 試験 |
|---|---|---|
| 015 `profile switch` で会話を保って移す | `scripts/profile.sh` `_cmd_switch` (respawn-pane + 旧 pid の終了待ち + resume) | `tests/test_profiles_switch.bats` / 受入 (D6) |
| 015 乗り換えの直後のアカウントの確認に答える | `lib/account-dialog.sh`、`lib/trust-dialog.sh` `watch_trust_dialog` | `tests/test_profiles_account.bats` |
| 016 休眠は保存のみ | `scripts/profile.sh` `_cmd_switch`、`lib/nav/nav-profile.sh` `profile_pick_move` | `tests/test_profiles.bats` (dormant 分岐は受入) |
| 017 作業中などは `--force` なしでは断る | `scripts/profile.sh` `_cmd_switch` (`session_attention` / `pane_input_set`) | 受入 |
| 018 対象が Tower の外のセッション・壊れ・自分・使えない profile なら断る | `scripts/profile.sh` `_cmd_switch` | `tests/test_profiles_switch.bats` / 受入 |
| 018 Code Mode の会話なら断る | `lib/account-dialog.sh` `profile_can_resume`、`scripts/profile.sh` `_cmd_switch` | `tests/test_profiles_account.bats` |

## 一覧と Navigator (REQ-012-019〜024)

| 要求 | 実装 | 試験 |
|---|---|---|
| 019 行の題の前の `[<名前>]` | `lib/nav/nav-build.sh` `_session_label` | 受入 |
| 020 `list --json` の `profile` (claude も名前で) | `scripts/session-list.sh` `_json_line` | `tests/test_profiles.bats` |
| 021 見出しの `new: <名前>` (幅が足りなければ省く) | `lib/nav/nav-render.sh` `render_list` | 受入 |
| 022 `p`/`P` の番号付き一覧と Esc | `lib/nav/nav-profile.sh` (`profile_pick_move` / `profile_pick_default` / `profile_pick_open`)、`lib/nav/nav-loop.sh` | `tests/test_profiles_nav.bats` (footer 合成) |
| 023 最初の指示の入力欄の Ctrl-P | `lib/nav/nav-newprompt.sh`、`lib/nav/nav-profile.sh` `_profile_cycle_new`、`lib/nav/nav-actions.sh` (`--profile` を session-add へ) | `tests/test_profiles_nav.bats` |
| 024 行が違うときの `p` の案内・断りの 1 行 | `lib/nav/nav-profile.sh` `profile_pick_move` | 受入 |

## MCP と文書 (REQ-012-025〜026)

| 要求 | 実装 | 試験 |
|---|---|---|
| 025 MCP の `start_session`/`ask_project` の `profile`、`list_sessions` の `profile` | `mcp-server/tower_mcp.py` | `mcp-server/tests/test_tower_mcp.py` (pytest、CI) |
| 026 `tower help`・Navigator ヘルプ・README・tower スキル | `scripts/tower.sh` `show_help`、`lib/nav/nav-render.sh` `show_help`、`README.md`、`skills/tower/SKILL.md` | `tests/test_profiles.bats` |

## 未実装・注記

- 全 26 要求を実装済み。未実装はない。
- Navigator の `p`/`P`/Ctrl-P の「実際の tmux 内でのキー入力」は bats では駆動しない
  (端末が要る)。副作用のない部品 (footer 合成・候補の循環) を `tests/test_profiles_nav.bats` で
  覆い、端末が要る部分は受入シナリオと D2 の実 Navigator での確認に委ねる。
- D4 (本物の DeepSeek での確認) は PR の前に実施した。開始、休眠からの再開、両方向の乗り換え、休眠中の変更のあとの開始で、会話の内容を引き継いで応答した。結果は #264 に書く。
