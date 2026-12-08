# 受入シナリオ — インスタントセッション(使い捨ての問い合わせ)
#
# タグ規約: @UF-008-NNN(ちょうど1個)@REQ-008-NNN(1個以上)@core/@important
# 実行系: tests/test_acceptance_008.bats(@test 名 = シナリオ名)と
#         mcp-server/tests/test_tower_mcp.py(MCP のシナリオ。@test 名の代わりに関数名を末尾の注記に書く)
# ランナ: value/008-instant-ask/acceptance/run.sh

機能: プロジェクトと質問を渡すと、使い捨ての Claude が答える。Tower にはセッションが残らず、問いと答えの記録と Claude の会話記録が残る

  @UF-008-001 @REQ-008-001 @core
  シナリオ: 質問を渡すと、答えを待たずに問い合わせの id が返る
    前提 Claude が答えるまでに時間がかかる
    もし ディレクトリと質問を渡して tower ask start を実行する
    ならば すぐに id が出力される
    かつ その問い合わせの状態は running である

  @UF-008-001 @REQ-008-002 @REQ-008-003 @core
  シナリオ: Claude はそのディレクトリで、ファイルの読み取りと編集を許され、承認の要るほかの操作は確認せずに拒否する設定で起動される
    もし ディレクトリと質問を渡して問い合わせる
    ならば Claude はそのディレクトリで、質問を標準入力から受け取る
    かつ Claude の引数は、確認を求めずに拒否する設定・読み取りと編集のツール・MCP サーバーを起動しない設定を含む
    かつ Claude の引数は、会話記録・設定ファイル・hooks を無効にする設定を含まない

  @UF-008-001 @REQ-008-004 @core
  シナリオ: Claude が答えると、状態が ok になり、問いと答えと会話記録の session id が記録に残る
    もし 問い合わせが終わるまで待つ
    ならば tower ask show は状態 ok と答えの本文と session id を出力する
    かつ 記録には問いと答えと session id が残り、Claude の途中の出力は残らない

  @UF-008-002 @REQ-008-005 @core
  シナリオ: 時間の上限を超えると、Claude が止められ、そこまでの答えが timeout の状態で読める
    前提 Claude は答えの一部を書いたあと、終わらない
    もし 上限を 2 秒にして問い合わせる
    ならば 上限を過ぎると Claude のプロセスは止まっている
    かつ tower ask show は状態 timeout と、そこまでの答えを出力する

  @UF-008-002 @REQ-008-006 @important
  シナリオ: 拒否された操作が、答えに添えて返る
    前提 Claude は承認の要るコマンドを拒否されたあとで答える
    もし 問い合わせが終わるまで待つ
    ならば tower ask show の出力に、拒否された操作が含まれる

  @UF-008-002 @REQ-008-007 @core
  シナリオ: Claude が失敗すると、状態が failed になり、理由が返る
    前提 Claude はエラーを出して 0 以外で終わる
    もし 問い合わせが終わるまで待つ
    ならば tower ask show は状態 failed と、エラーの内容を出力する

  @UF-008-002 @REQ-008-007 @important
  シナリオ: 実行していたプロセスが状態を書かずに終了した問い合わせは failed になる
    前提 状態がなく、記録された pid のプロセスがない問い合わせがある
    ならば tower ask show はその問い合わせを failed と出力する

  @UF-008-001 @REQ-008-008 @core
  シナリオ: MCP の ask_project は、待ち時間のうちに出た答えを返す
    もし ask_project にプロジェクト名と質問を渡す
    ならば プロジェクトはディレクトリに解決され、答えと状態 ok が返る
    # mcp-server/tests/test_tower_mcp.py::test_ask_project_returns_the_answer_when_it_comes_in_time

  @UF-008-002 @REQ-008-008 @core
  シナリオ: MCP の ask_project は、答えが間に合わなければ id を返し、wait_for_ask で続きを待てる
    もし 答えが待ち時間のうちに出ない問い合わせを ask_project で始める
    ならば done が false で id が返る
    かつ その id で wait_for_ask を呼ぶと、答えが返る
    # mcp-server/tests/test_tower_mcp.py::test_ask_project_hands_back_an_id_and_wait_for_ask_finishes_it

  @UF-008-003 @REQ-008-009 @important
  シナリオ: tower ask list は問い合わせを新しい順に出力し、上限を超えた古い記録を削除する
    前提 記録の上限が 2 件である
    もし 問い合わせを 3 件実行する
    ならば tower ask list は新しい 2 件を新しい順に出力する
    かつ 最も古い記録は削除されている

  @UF-008-001 @REQ-008-010 @important
  シナリオ: Claude Code のセッションの中から問い合わせても、そのセッションの環境変数は Claude に渡らない
    前提 CLAUDECODE・CLAUDE_CODE_ENTRYPOINT・TMUX が設定されている
    もし 問い合わせる
    ならば 問い合わせの Claude の環境には、それらの変数がない

  @UF-008-001 @REQ-008-011 @important
  シナリオ: 存在しないディレクトリ・空の質問・範囲外の上限では、問い合わせを作らずに終了コード 2 で終わる
    もし 存在しないディレクトリ、空の質問、上限 0 秒、上限 901 秒のそれぞれで tower ask start を実行する
    ならば どれも終了コード 2 で終わり、問い合わせの記録は作られない
    かつ 上限を指定しない問い合わせの上限は 300 秒である
