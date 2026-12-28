# プロファイル — UX

feature-id: 012-provider-profiles

利用者は、Claude の利用枠を使わないセッションを一覧で見分ける。また、開始の前に既定を変え、動いているセッションを会話を保って移す。プロファイルは、接続先とモデルを決める環境変数の組に付けた名前である。番号は [userflows.md](../userflows.md)(UF)と [requirements.md](../requirements.md)(REQ)のものである。色は [DESIGN.md](../DESIGN.md) で決める。

## 画面と経路

| 画面 | 扱う経路 | 入り方 |
|---|---|---|
| 一覧 | UF-012-001〜005 | 既定の画面 |
| 選ぶ行(画面の下端) | UF-012-001, UF-012-002, UF-012-004 | `p`(このセッション)、`P`(新しいセッションの既定) |
| 最初の指示の入力欄 | UF-012-001 | プロジェクトの行で Enter。Ctrl-P で変える |
| 端末(tower profile) | UF-012-001, UF-012-003, UF-012-005 | コマンド |

## ワイヤーフレーム

幅 72 桁。既定が deepseek で、カーソルが 2 行目のセッションにある:

```
Sessions [ACTIVE]  new: deepseek
 All 4  Ask 0  Reply 1  Done 0
checkout-web ─────────────────────────────────────────────────────
  ⠋ [deepseek] 縦画面の操作部を直す
    ストアの文言を直す
docs-site ────────────────────────────────────────────────────────
  ○ [deepseek] リンク切れを調べる

j/k:nav ↵:open Tab:filter /:find f:jump a:add c:copy D:del t:tile ?:help
```

`p` を押した直後の下端の行。`*` は今のプロファイルである:

```
Move this session to: 1 claude*  2 deepseek  Esc:cancel
```

`P` を押した直後:

```
New sessions use: 1 claude  2 deepseek*  Esc:cancel
```

最初の指示の入力欄。`claude` 以外のときだけ名前が出る:

```
checkout-web [deepseek]❯ 余白を直して▏  ↵:start ^P:profile esc:cancel
```

幅 40 桁。見出しに既定が入らないときは省く:

```
Sessions [ACTIVE]  new: deepseek
  ⠋ [deepseek] 縦画面の操作部を…
```

## 行ごとのキーの働き

| 行 | `p` | `P` |
|---|---|---|
| セッション(指示待ち) | 選ぶ行を出し、選ぶとすぐ再開する。行は `◐` になる | 選ぶ行を出し、全体の既定を変える |
| セッション(作業中・確認待ち・未送信の文あり) | 選んだあとに断り、理由を出す | 同上 |
| セッション(休眠) | 保存だけをする。行の印がすぐ変わる | 同上 |
| Tower の外・壊れたセッション | 理由を出す。選ぶ行は出さない | 同上 |
| プロジェクト・グループの見出し | `P` を案内する | 同上 |

## 文言

| 場面 | 文 |
|---|---|
| 乗り換えた | `Moved to deepseek — same conversation` |
| 休眠のセッションを変えた | `Will start with deepseek` |
| 既定を変えた | `New sessions use deepseek` |
| 作業中 | `✗ Still working — wait, or: tower profile switch deepseek --session ID --force`(幅が足りなければ後ろを省く) |
| 未送信の文がある | `✗ Unsent text in its input — send or clear it first` |
| 確認待ち | `✗ It is asking you something — answer it first` |
| プロジェクトの行 | `p moves a session; P sets the profile for new sessions` |
| プロファイルが 1 つだけ | `No other profile — see "tower profile list" to add one` |
| 起動中 | `✗ It is still starting — try again in a few seconds` |
| Code Mode の会話 | `✗ It runs in Claude's Code Mode, which cannot move to deepseek` |
| プロファイルの記録が壊れている | 行の印は `[?]`。再開すると `the recorded profile name is empty or damaged` と出し、起動しない |
| 使えないプロファイル | 選ぶ行に `2 deepseek✗` と出し、選ぶと理由を出す |

## 決めたこと

- 確認の問いは出さない。もう一度乗り換えれば戻り、作業中のセッションは断るためである。
- 選ぶ行は、既存の検索・ジャンプと同じく下端の行に出す。新しい画面は作らない。
- 10 件目からの候補は、番号のキーでは選べない。`tower profile switch` を使う。
- 下端の行のキーの一覧は 80 桁に達しているため、`p`・`P` はヘルプ(`?`)に書く。
