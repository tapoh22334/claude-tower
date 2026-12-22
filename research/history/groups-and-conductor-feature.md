---
id: groups-and-conductor-feature
kind: artifact
title: グループ・指揮者・完了の知らせ・グループ単位の並べ方
parent: groups-conductor-build
status: active
date: 2026-12-22
artifact: feature
based_on: [groups-and-conductor-build-decision, group-view-derived-from-project-order, done-notice-waits-for-empty-input]
sources: [value/011-groups-conductor/impl-map.md, https://github.com/tapoh22334/claude-tower/issues/239]
---
グループの記録は tmux-plugin/lib/groups.sh、知らせは lib/group-notices.sh と scripts/group-deliver.sh、並べ方は lib/nav/nav-groups.sh にある。

知らせを入力したあとに確認の画面が出て、送信できたかが分からないときは、もう一度送る。重複して届くほうが、失われるより害が小さい。
