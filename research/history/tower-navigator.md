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
does: "複数の Claude Code のセッションから、返事を待っているものを見つけて切り替えられる"
use: "tmux で `prefix + t` を押すと、一覧と切り替えの画面が開く。端末に一覧だけを出すときは `tower list` を実行する。Claude のセッションでは「全セッションの名前を付け直して」のように頼む"
sample: https://github.com/tapoh22334/claude-tower#readme
checked: 2026-12-23
note: "tmux と Claude Code が要る。開発中のため、操作が変わることがある"
sources:
  - "README.md"
  - "tmux-plugin/scripts/tower.sh"
  - "skills/tower/SKILL.md"
---

一覧の画面(Navigator)、コマンド `tower`、Claude に頼むためのスキルを 1 つの道具として扱う。2026-12-23 に `tower list` と `tower group list` を実行し、動作中のセッションとグループが出ることを確かめた。
