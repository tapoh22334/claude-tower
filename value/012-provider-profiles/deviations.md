# 012-provider-profiles — 設計とのずれ

要求の本文は変えていない。実際の Claude Code 2.1.358 で確かめたあとに、次の 2 点を加えた。

- **アカウントの確認(REQ-012-015・016):** 開始したときと異なる認証情報で会話を再開すると、Claude Code は「This session belongs to another account」という確認で停止する。乗り換えの直後に限り、Tower がこの確認に答える。答えると、会話は新しい ID に複製され、元の記録は変わらない。`claude -p` での試作では、この確認は表示されなかった。
- **Code Mode の会話(REQ-012-018):** Code Mode で開始した会話を、Claude Code は別の接続先で再開できない。`--force` を指定しても、`--fork-session` を指定しても同じである。Tower は、セッションを止める前に乗り換えを断る。Code Mode を無効にするプロファイルで開始した会話は、どちらの向きにも移せる。

補足 (ずれではないが、実装上の判断):

- `tower ask` の実行 (`scripts/ask-exec.sh`) は、プロファイルが `claude` のときも
  常に `scripts/profile-exec.sh` を経由する。これは REQ-012-006 (元のプロファイルの変数を
  引き継がない) の scrub を `claude` でもするためである。プロファイルが設定した変数
  だけが除かれ、利用者自身の `ANTHROPIC_*` は残る (requirements.md の矛盾の点検どおり)。
- Navigator の `p`/`P` は、選ぶ行に使えないプロファイルも `✗` を付けて出し、選ぶと
  理由を 1 行で出す (ux/README.md の文言どおり)。
- Navigator の Ctrl-P (REQ-012-023) は候補を一覧の順に循環し、`claude` に戻ると
  折り返す。使えない定義も候補に含まれる (起動時に理由が出て止まる)。これは
  推奨 (推奨) であり、ux に「使えない候補を除く」とは書かれていないための最小実装である。
