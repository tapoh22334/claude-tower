# 受入シナリオ — セッションを始められるプロジェクトの一覧(MCP の list_projects)
#
# タグ規約: @UF-010-NNN(ちょうど1個)@REQ-010-NNN(1個以上)@core/@important
# 実行系: tests/test_acceptance_010.bats(@test 名 = シナリオ名)と
#         mcp-server/tests/test_tower_mcp.py(MCP のシナリオ。関数名を末尾の注記に書く)
# ランナ: value/010-mcp-list-projects/acceptance/run.sh

機能: セッションを始められるプロジェクトの名前を一覧で確かめ、その名前でセッションを始められる

  @UF-010-001 @REQ-010-001 @core
  シナリオ: 登録したプロジェクトが登録の順に、続けて ~/working の直下が名前の順に、重複なく 1 行に 1 つ出力される
    前提 ~/working の外のプロジェクトと ~/working/zeta を登録している
    もし tower project list を実行する
    ならば 登録の順に 2 つ、続けて登録していない ~/working/alpha が出力される

  @UF-010-001 @REQ-010-002 @core
  シナリオ: 存在しない登録・隠しディレクトリ・worktree は出力されず、worktree はリポジトリ本体で出力される
    前提 消えたディレクトリを登録しており、~/working に .cache と worktree の alpha-wt がある
    もし tower project list を実行する
    ならば alpha と zeta だけが出力される
    もし ~/working の外のリポジトリの worktree を ~/working に置く
    ならば そのリポジトリ本体が出力される

  @UF-010-001 @REQ-010-003 @core
  シナリオ: --json は name・dir・registered・sessions を持つ配列を出力する
    もし tower project list --json を実行する
    ならば 各プロジェクトの name・dir・registered・sessions が JSON の配列で出力される

  @UF-010-001 @REQ-010-001 @REQ-010-005 @core
  シナリオ: セッションは Navigator と同じく本体のプロジェクトに数えられ、登録した親のディレクトリには数えられない
    前提 ~/working 自体を登録しており、alpha と その worktree と、外のディレクトリにセッションがある
    もし tower project list --json を実行する
    ならば worktree のセッションは alpha に、外のセッションはそのディレクトリに数えられ、~/working には数えられない

  @UF-010-001 @REQ-010-004 @important
  シナリオ: help に project list の行があり、知らない引数は exit 2 で断られる
    もし tower.sh help を実行する
    ならば project list の行がある

  @UF-010-001 @REQ-010-005 @core
  シナリオ: list_projects は各プロジェクトの欄を、最近の活動の順に返す
    前提 3 つのプロジェクトのうち 2 つにセッションがある
    もし list_projects を呼ぶ
    ならば 最後の活動が新しい順に並び、セッションのないものが後ろに来る
    # mcp-server/tests/test_tower_mcp.py::test_list_projects_returns_fields_in_recent_order

  @UF-010-002 @REQ-010-006 @core
  シナリオ: query で名前かディレクトリの語で絞り込める
    もし list_projects に query を渡す
    ならば 名前とパスに語のすべてを含むものだけが返る
    # mcp-server/tests/test_tower_mcp.py::test_list_projects_query_filters

  @UF-010-001 @REQ-010-007 @core
  シナリオ: 返した project を start_session に渡すと、そのディレクトリで始まる
    もし list_projects の各項目の project で start_session を呼ぶ
    ならば どれもその項目の dir でセッションが始まる
    # mcp-server/tests/test_tower_mcp.py::test_list_projects_project_round_trips_through_start_session

  @UF-010-002 @REQ-010-007 @important
  シナリオ: 同じ名前のプロジェクトが複数あるときは、project にパスが入る
    前提 ~/working の外に、同じ名前の登録が 2 つある
    もし list_projects を呼ぶ
    ならば その 2 つの project はどちらもパスである
    # mcp-server/tests/test_tower_mcp.py::test_list_projects_gives_the_path_when_the_name_is_ambiguous

  @UF-010-001 @REQ-010-008 @core
  シナリオ: 登録した ~/working の外のプロジェクトを名前で始められ、同名が複数なら失敗する
    前提 ~/working の外に登録したプロジェクトがあり、そこにセッションはない
    もし その名前で start_session を呼ぶ
    ならば そのディレクトリでセッションが始まる
    # mcp-server/tests/test_tower_mcp.py::test_start_session_resolves_a_registered_project_name

  @UF-010-002 @REQ-010-008 @important
  シナリオ: 同じ名前のセッションのディレクトリがあっても、一覧のプロジェクトを名前で始められる
    前提 一覧のプロジェクト monitoring とは別に、monitoring という名前のフォルダーでセッションが動いている
    もし monitoring で start_session を呼ぶ
    ならば 一覧のプロジェクトでセッションが始まる
    # mcp-server/tests/test_tower_mcp.py::test_a_session_folder_of_the_same_name_does_not_shadow_a_listed_project

  @UF-010-001 @REQ-010-009 @important
  シナリオ: 説明文と SKILL.md に使い方がある
    ならば INSTRUCTIONS と skills/tower/SKILL.md に list_projects と tower project list がある
    # mcp-server/tests/test_tower_mcp.py::test_list_projects_is_documented
