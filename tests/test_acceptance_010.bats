#!/usr/bin/env bats
# Acceptance for 010-mcp-list-projects (#235): `tower project list` prints
# the directories a session can be started in by name. Test names equal the
# scenario names in
# value/010-mcp-list-projects/acceptance/010-mcp-list-projects.feature (the
# MCP scenarios are in mcp-server/tests/test_tower_mcp.py).

load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"

setup() {
    source_common
    setup_test_env
    export TOWER_PROJECTS_DIR="$BATS_TEST_TMPDIR/working"
    W=$(mkdir -p "$TOWER_PROJECTS_DIR" && cd "$TOWER_PROJECTS_DIR" && pwd -P)
    OUT=$(mkdir -p "$BATS_TEST_TMPDIR/srv/monitoring" && cd "$BATS_TEST_TMPDIR/srv/monitoring" && pwd -P)
    mkdir -p "$W/zeta" "$W/alpha" "$W/.cache" "$W/alpha-wt"
    echo "gitdir: $W/alpha/.git/worktrees/alpha-wt" >"$W/alpha-wt/.git"
}

teardown() {
    teardown_test_env
}

_list() { env -u TMUX -u TMUX_PANE "$T" project list "$@"; }

@test "登録したプロジェクトが登録の順に、続けて ~/working の直下が名前の順に、重複なく 1 行に 1 つ出力される" {
    register_project "$OUT"
    register_project "$W/zeta"
    run --separate-stderr _list
    [ "$status" -eq 0 ]
    [ "$output" = "$OUT"$'\n'"$W/zeta"$'\n'"$W/alpha" ]
}

@test "存在しない登録・隠しディレクトリ・worktree は出力されない" {
    mkdir -p "$BATS_TEST_TMPDIR/gone"
    register_project "$BATS_TEST_TMPDIR/gone"
    rmdir "$BATS_TEST_TMPDIR/gone"
    run --separate-stderr _list
    [ "$status" -eq 0 ]
    [ "$output" = "$W/alpha"$'\n'"$W/zeta" ]
}

@test "--json は name・dir・registered を持つ配列を出力する" {
    register_project "$OUT"
    run --separate-stderr _list --json
    [ "$status" -eq 0 ]
    got=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), sort_keys=True))')
    want=$(python3 -c 'import json,sys; print(json.dumps([{"name":"monitoring","dir":sys.argv[1],"registered":True},{"name":"alpha","dir":sys.argv[2]+"/alpha","registered":False},{"name":"zeta","dir":sys.argv[2]+"/zeta","registered":False}], sort_keys=True))' "$OUT" "$W")
    [ "$got" = "$want" ]
}

@test "help に project list の行があり、知らない引数は exit 2 で断られる" {
    run "$T" help
    [[ "$output" == *"project list"* ]]
    run --separate-stderr _list --bogus
    [ "$status" -eq 2 ]
}
