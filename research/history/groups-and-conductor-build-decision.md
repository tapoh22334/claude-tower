---
id: groups-and-conductor-build-decision
kind: decision
title: グループと指揮者を Tower に作り、指揮者の振る舞いはスキルに置く
parent: groups-conductor
date: 2026-12-22
decided_by: session
based_on: [groups-owner-firm, groups-owner-tentative, children-reported-before-done-result]
opens: [groups-conductor-build]
closes: [child-reports-before-done]
sources: [https://github.com/tapoh22334/claude-tower/issues/239, value/011-groups-conductor/orient.md]
---
所属と指揮者の記録がないと、一覧でまとまりを見つけられず、完了を知らせる相手も決まらない。

捨てた案は 3 つある。何もしない案、名前の接頭辞で代える案、Claude Code のサブエージェントに任せる案である。理由は orient.md の「作らない選択肢」に書いた。

完了の知らせは、今は子の報告と重なる。スキルで子の最後の報告をやめ、完了の知らせだけにまとめる。
