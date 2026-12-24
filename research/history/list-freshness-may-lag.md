---
id: list-freshness-may-lag
kind: proposition
form: claim
title: 一覧の内容は多少古くてよいが、Navigator の表示と操作への応答は損なわない
themes: [session-list]
status: stated
decided_by: requester
date: 2026-12-15
sources: [https://github.com/tapoh22334/claude-tower/issues/170#issuecomment-7721263349]
activity: implementation
---
一覧の作成の負荷が大きい問題(#170)を任せるときに、依頼者は次のように述べた。

> ユーザーの体感の反応(Navigator の表示の速さ、操作への応答)は損なわないこと。一方、一覧の鮮度はそこまで厳密でなくてよい(キャッシュや差分更新、更新の間隔を空けるなどで多少古くなるのは構わない)と本人が言っている。
