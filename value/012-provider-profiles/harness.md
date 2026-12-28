# セッションごとのプロファイル — 品質の担保

feature-id: 012-provider-profiles

## 検知したい欠陥

| ID | 欠陥 | 実績 | 検知 |
|---|---|---|---|
| D1 | 実行中のセッションの環境変数が、別のセッションに漏れる | #165・#167 | tests/test_profiles_env.bats で、元の変数を持つ環境から起動する |
| D2 | 配列の編集が `$(...)` の中で失われる | nav-build の過去の修正 | tower-reviewer と、本物の Navigator での試験 |
| D3 | 一覧の生成で fork が増える | #205・#226 | 読み取りの関数に `$(...)` がないことの試験 |
| D4 | 偽の claude では通り、本物では動かない | ask・trust dialog | マージの前に、本物の DeepSeek で対話のセッションを 1 回開始する |
| D5 | キーの値が記録に残る | 新しい種類 | 目印の文字列をキーにし、全出力から探す |
| D6 | 動いている会話を 2 つのプロセスが書く | #176 | 乗り換えで、前のプロセスの終了を待ってから再開する試験 |

## ゲート

| ゲート | 位置 | 守る要素 | 防ぐ欠陥 |
|---|---|---|---|
| lint-requirements・generate-trace | 要求・フロー・追跡 | 全部 | 漏れ |
| bats(単体と受入) | construct・受入 | core・supporting | D1〜D3・D5・D6 |
| tests/integration・tests/e2e | 受入 | 既存の動き | 回帰 |
| pytest(mcp-server) | 受入 | generic | 回帰 |
| shellcheck | CI | 全部 | 引用の誤り |
| 本物の DeepSeek での 1 回 | PR の前と deploy | core | D4 |

## レビュー

- 使う: tower-reviewer(tmux-plugin/)、code-practice-reviewer(キーの扱いと mcp-server/)
- 使わない: architecture-reviewer(部品は増えない)、document-reviewer(README への追記だけ)

## 構築層への要求

- キーを読むのは、起動する直前のプロセス(scripts/profile-exec.sh)だけにする。Tower のほかの部分は、ファイルが読めるかだけを確かめ、値を変数に代入しない。
- エラーの文に、定義の行や値を含めない。変数の名前とファイルの場所だけを書く。
- 一覧の生成で使う読み取りは、結果を変数に代入する関数にし、`$(...)` を使わない。
- lib/profiles.sh は common.sh に依存させない(ask-exec.sh が common.sh を読まないため)。
- 1 ファイル 500 行まで。common.sh と nav-render.sh は既に超えているため、加えるのは呼び出しだけにする。
- 試験は CLAUDE_TOWER_PROFILE_DIR を隔離する。

## 模擬実装に置き換えた外部依存

| 依存 | 模擬 | 本物で試す手順 |
|---|---|---|
| Claude Code と DeepSeek の API | 環境変数と引数を記録する偽の claude | 隔離したソケットと metadata で `tower open --profile deepseek --prompt` を実行し、画面の応答と、記録のモデルの欄を確かめる。続けて休眠からの再開と乗り換えを実行する |
