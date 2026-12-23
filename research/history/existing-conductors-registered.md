---
id: existing-conductors-registered
kind: decision
title: 手作業で用意していた指揮者 3 つを、Tower のグループに登録する
parent: groups-conductor
date: 2026-12-23
decided_by: requester
commitment: tentative
based_on: [groups-and-conductor-build-decision]
sources: [https://github.com/tapoh22334/claude-tower/issues/239, https://github.com/tapoh22334/dotfiles/issues/193]
---
本人の言葉は次のとおりである。「一旦」とあるため仮決めとする。見てから覆してよい。

> 一旦許可していいよ。その新しい仕組みに基づいて。

本人は、手順の案の中身までは読んでいない。案のうち次の 2 点は、セッションが実行のときに決めた。

- 登録する子は、案に書いた一覧ではなく、登録した時点で作業が残っていた子にした。一覧を書いたあとに、完了した子と新しく始まった子があったためである。
- 現在の子が自分で送る報告は、そのまま続けさせることにした。稼働中の子への指示を変えないためである。完了の知らせと重なることがある。

戻すときは `tower group rm "<グループ>" --force` を実行する。セッションは残る。
