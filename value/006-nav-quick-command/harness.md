# `:` からのクイック実行 — 品質ハーネス

feature-id: 006-nav-quick-command

> 小機能に近いため簡略化した(vf-pipeline「小さく回す場合」)。

## 検知したい欠陥クラス

| ID | 名称 | 症状 | 実績 | 検知する工程 |
|---|---|---|---|---|
| DEF-001 | 画面と共有状態の不一致 | 右ペインが履歴の結果を表示したまま元の表示に戻らない。古い Navigator の状態ファイルが新しい Navigator に影響する | #37、#100、記憶「Tower navigator shared state files」 | 受入(REQ-006-010・REQ-006-024)+ tower-reviewer |
| DEF-002 | 入れ子の tmux クライアント | 右ペインの切り替えで、ペインの中にクライアントが入れ子になる | #37 | tower-reviewer |
| DEF-003 | 端末の echo とカーソルの異常 | 入力欄を閉じたあと、押したキーが一覧に表示される | 003・004 の sub-flow | 受入(REQ-006-020)+ tower-reviewer |
| DEF-004 | 許可の漏れ | バックグラウンドの Claude が、確認なしにファイルを書き換える | (新規。答える人がいない場所で起きると元に戻せない) | 受入(REQ-006-004) |
| DEF-005 | ヘルプの画面外へのはみ出し | 80×24 で見出しが画面外に押し出される | #131 の初回 CI | 受入(REQ-006-014) |
| DEF-006 | キー処理の停止 | 指示の送信や失敗の確認で、一覧が j/k に反応しなくなる | #97 | 受入(REQ-006-002)+ tower-reviewer |

## ゲート配置

| ゲート | 判定方法 | 採否 |
|---|---|---|
| GATE-req-lint | `lint-requirements.py` | 採用 |
| GATE-flow-coverage | 要求とフローの双方向の対応 | 採用 |
| GATE-review | tower-reviewer | 採用 |
| GATE-acceptance | 中核フローの全通過 | 採用 |
| GATE-trace | 未対応の要求がゼロ | 採用 |

## 受入の実行方法

本物の Claude は呼ばない。`CLAUDE_TOWER_QUICK_CMD_CLAUDE` に偽の claude を指定し、渡された引数・標準入力・起動ディレクトリを記録させる。REQ-006-004 は、偽の claude が受け取った許可の引数(`--permission-mode dontAsk`・`--tools`・`--allowedTools`)で判定する。本物の Claude が `dontAsk` で書き込みを拒否することは、2026-11-30 に手動で確認した(`touch` が `permission_denials` に記録された)。
