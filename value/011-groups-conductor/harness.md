# グループと指揮者 — 品質の仕組み

feature-id: 011-groups-conductor

## 検知したい欠陥クラス

| 欠陥 | 実績 | 検知する場所 |
|---|---|---|
| `$(...)` の中で配列を変え、変更が消える | Navigator で複数回 | tower-reviewer、本物の関数を続けて呼ぶ単体試験 |
| 楽観的な編集を、古い cache の読み込みが戻す | Navigator で複数回 | グループ単位で編集し、cache を書き、読み直す単体試験 |
| `dir:` の行を前提にした箇所の直し漏れ | 新しい id を足すため起こりうる | requirements.md の「使う箇所」と、箇所ごとの試験 |
| 送った文が、許可の確認の答えや利用者の書きかけに混ざる | #157 で対策した欠陥の再発 | 本物の tmux の画面での送信の試験 |
| グループを使わない利用者の画面が変わる | なし(REQ-011-024 の約束) | グループ 0 件で、描画の出力が変更前と一致する試験 |

## ゲート配置

| ゲート | 守る要素 | 位置 |
|---|---|---|
| bats(`make test`)と pytest | core・supporting | 構築の出口と CI |
| tests/integration・tests/e2e | core(知らせ・並べ方) | 構築の出口(手元)と CI |
| tower-reviewer・code-practice-reviewer | core | PR の前 |
| screen-review(厚さ full) | グループ単位の並べ方 | PR の前 |
| acceptance/run.sh | 全要素 | PR の前 |
| スキルだけを読んだサブエージェントの一巡 | 指揮者のスキル | dotfiles の PR の前 |

選ばないレビュアー: architecture-reviewer(構成を変えない)、document-reviewer(文書は ja-review で見る)。

## 計測

VH-001 の外れ判定は、`tower group list --json` のグループの数と、利用者の会話の記録で見る。新しい記録の仕組みは足さない。

## 構築層への要求

- cache と `build_session_list` は、プロジェクト単位の並びだけを持つ。グループ単位の並びは、読み込んだ配列から毎回導く
- グループの記録は `lib/groups.sh` だけが読み書きする。書き込みはロックと一時ファイルの改名で行う
- 1 行の描画と 1 回の並べ替えで、行ごとに fork しない
- 配列を変える関数は、`$(...)` に入れずに呼ぶ
- `common.sh` に機能を足さない(読み込みの 1 行だけ)。新しいファイルは 500 行以下にする
- 知らせの送信は、`tower done` から切り離した 1 つのプロセスがする。指揮者ごとに同時に 1 つだけ動かす
- 試験は `CLAUDE_TOWER_METADATA_DIR`・`CLAUDE_TOWER_SESSION_SOCKET`・`CLAUDE_TOWER_NAV_STATE_DIR` を一時ディレクトリに向ける
- 禁止: 新しい外部のコマンドへの依存、パターンでの `pkill`

### 模擬実装に置き換えた外部依存
- 知らせを受け取る Claude: 試験では、画面を真似たスクリプトを使う。構築のあとに、隔離した Tower で本物の Claude に 1 回届けて確かめる
