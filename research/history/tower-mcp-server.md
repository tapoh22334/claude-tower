---
id: tower-mcp-server
kind: artifact
artifact: tool
title: "Tower の MCP サーバー(Claude アプリからの操作)"
themes: [app-connector-server]
activity: implementation
status: active
date: 2026-12-23
url: https://github.com/tapoh22334/claude-tower/blob/main/mcp-server/tower_mcp.py
catalog: tool
does: "スマートフォンの Claude アプリから、自宅のセッションの状態を聞き、指示を送れる"
use: "スマートフォンの Claude アプリに「止まっているセッションはある?」「○○のセッションに続けてと伝えて」のように頼む"
sample: https://github.com/tapoh22334/claude-tower#from-the-claude-app
checked: 2026-12-23
note: "使えるのは、サーバーを常駐させ、Claude のコネクターに登録したアカウントだけである"
sources:
  - "mcp-server/tower_mcp.py"
  - "mcp-server/tower-mcp.service"
based_on: [list-projects-scope, mcp-sign-in-one-browser]
---

2026-12-23 に、Claude のコネクターを通して `list_groups` を呼び出し、グループの一覧が返ることを確かめた。スマートフォンのアプリからの呼び出しは、この日には確かめていない。
