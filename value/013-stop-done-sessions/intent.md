# 意図 — 完了のセッションの停止

完了のセッションが止まっているか、なぜ動いているかを伝える文を決める。画面の言葉は、既存の Navigator に合わせて英語にする。

## 前提(どの単位でも満たす)
- アクセシビリティ: 色だけで意味を表さない。状態は文で示す。
- 誤りからの回復: 止まったセッションは、開けば元に戻る。

## 単位の一覧
| 単位 | 種類 | 対応(UF-ID・要素) | 読み手の状態 | 利用者の課題 | 主な意図 | 従の意図 | 時間幅 | 担当の族 |
|---|---|---|---|---|---|---|---|---|
| U-00 | 画面 | UF-013-001、要約のカード | 完了の行を選んだ | 要約を読み、外すか続けるかを決める | やり遂げさせる | わからせる | 数十秒 | 使う |
| U-01 | 文 | UF-013-002、カードの理由の行 | 要約を読み終えた | まだ動いている理由を知り、取り消すかを決める | わからせる | やり遂げさせる | 瞬間 | 使う |
| U-02 | 文 | UF-013-001・003、カードの停止の行 | 要約を読み終えた | 続きを頼めるかを知る | やり遂げさせる | わからせる | 瞬間 | 使う |
| U-03 | 文 | UF-013-003、`r` の案内文 | 休眠を戻そうとした | 完了のものが対象でないことを知る | わからせる | やり遂げさせる | 次のキーまで | 使う |

## 単位ごとの意図
### U-00 要約のカード
- 意図の文: 利用者は、要約を読んで、外すか続けるかを決める。主役は要約である。
- U-01 と U-02 は同時に出ない。どちらも、要約のあとの空行の次、操作の行の直前の同じ 1 行に置く。色・記号・枠を付けず、本文と同じ文字にする。黄は「完了、要約が未読」、赤は警告の意味に使っているためである。
- 検証の形: カードを開いたまま状態が変わると、その行が変わる

### U-01 理由の行
- 意図の文: 利用者は、残っている作業を続けるか取り消すかを決めるために、止まっていない理由を 1 行で読む。
- 文言は次の表のとおりである。同じ文を、`held` と `tower stop` の出力に使う。複数が当たるときは、上の行を優先する。

| 条件 | 文言(`Still running: ` に続ける) |
|---|---|
| 確認か質問が出ている | `a question on its screen waits for your answer` |
| 送信していない文がある | `its input holds text that was not sent` |
| バックグラウンドの処理がある | `a background task has not finished` |
| 端末で開いている | `a terminal has it open` |
| 別のペインかウィンドウがある | `it has another pane or window` |
| 予約か watch がある | `a scheduled prompt or a watch is still set` |
| 再開できない | `it could not be reopened: its transcript or directory is gone` |
| 画面を読めない | `Tower cannot read its screen` |
| 停止の対象でない | `Tower does not stop it by itself (tower stop --done does)` |

- 応答の途中と待ち時間の間は、行を出さない。何もしなくても止まり、利用者の行動が変わらないためである。行がなければ、まもなく止まる。
- 検証の形: 行だけを読んで、何が残っているかがわかる

### U-02 停止の行
- 意図の文: 利用者は、止まっているセッションにも、開いて続きを頼む。
- 文言: `Stopped. Opening it continues the conversation.`
- 休眠のときだけに出す。ディレクトリか会話の記録がなければ `Stopped. It cannot be reopened: its transcript or directory is gone.` を、Tower の外で動いていれば `It runs outside Tower.` を出す。
- 検証の形: 既存の操作の行(`i / Enter: open the session`)と同じ「open」の語でつながる

### U-03 `r` の案内文
- 意図の文: 利用者は、`r` が完了のものを始めなかったことを知り、必要なら 1 本を開く。
- 文言: 完了のものだけが休眠しているとき `Only done sessions are dormant here; r skips them, Enter on a ✔ row opens it`。混ざるとき `Started 3 session(s), 2 done left stopped`。一部が失敗したとき `Started 2, 1 failed, 2 done left stopped: <理由>`
- 次のキーを押すまで残す
- 検証の形: 文を読んで次の操作がわかる

## 未決
- なし
