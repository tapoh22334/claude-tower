---
id: tower-navigator
kind: artifact
artifact: tool
title: "Tower(Claude Code のセッションの一覧と切り替えの画面)"
themes: [session-list]
activity: implementation
status: active
date: 2026-12-23
url: https://github.com/tapoh22334/claude-tower
catalog: app
does: "複数の Claude Code のセッションから、返事を待っているものを見つけて切り替えられる。接続先とモデルを、セッションごとに選べる。完了にしたセッションは、一覧に残したままプロセスを止め、メモリを解放する"
use: "tmux で `prefix + t` を押すと、一覧と切り替えの画面が開く。端末に一覧だけを出すときは `tower list` を実行する。Claude のセッションでは「全セッションの名前を付け直して」のように頼む。接続先を変えるときは、`tower open --profile <名前>` で開始するか、`tower profile switch <名前>` で切り替える。止まった完了のセッションは、`Enter` か `tower send` で会話の続きから再開する"
sample: https://github.com/tapoh22334/claude-tower#readme
checked: 2026-12-31
note: "tmux と Claude Code が要る。開発中のため、操作が変わることがある。Code Mode で開始した会話は、別の接続先に切り替えられない"
sources:
  - "README.md"
  - "tmux-plugin/scripts/tower.sh"
  - "skills/tower/SKILL.md"
---

一覧の画面(Navigator)、コマンド `tower`、Claude に頼むためのスキルを 1 つの道具として扱う。2026-12-23 に `tower list` と `tower group list` を実行し、動作中のセッションとグループが出ることを確かめた。2026-12-28 に、DeepSeek のプロファイルのセッションの開始・再開と、Claude との両方向の切り替えを実行し、会話を引き継いで応答することを確かめた。 2026-12-31 に、完了のセッションの停止と再開を実行し、会話が続きから再開することを確かめた。
