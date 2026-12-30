---
id: stop-done-feature
kind: artifact
artifact: feature
title: 完了の印が付いたセッションのプロセスを止める監視と、`tower stop`
themes: [session-state-detection]
means_for: stop-done-sessions-build
status: active
date: 2026-12-31
based_on: [stop-done-build-decision, stop-done-hold-when-unsure]
sources: [https://github.com/tapoh22334/claude-tower/pull/273, value/013-stop-done-sessions/trace.md, https://github.com/tapoh22334/claude-tower/issues/271]
skills: [full-auto, github-tickets, ja-review, safe-close]
---
コードは tmux-plugin/lib/stop-done.sh と tmux-plugin/scripts/stop-watch.sh、session-stop.sh にある。

2026-12-31 に、動作中の Tower に反映した。完了の 62 本のうち 61 本が止まった。利用できるメモリは 12,115 MB から 22,151 MB に増えた。測定の間もほかのセッションは動いていたため、差にはその増減も含まれる。61 本のうち 1 本は、反映のあとに完了の印が付き、監視が自動で止めた。

先に 1 本を止め、再開した。完了の印と要約が残った。前の会話が画面に表示された。残る 1 本は、会話の記録かディレクトリがなく、再開できないため止めていない。
