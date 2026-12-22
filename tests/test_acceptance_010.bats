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
    mkdir -p "$W/zeta" "$W/.cache"
    _repo "$W/alpha"
    git -C "$W/alpha" worktree add -q "$W/alpha-wt" 2>/dev/null
}

_repo() {
    git init -q "$1"
    git -C "$1" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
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

@test "存在しない登録・隠しディレクトリ・worktree は出力されず、worktree はリポジトリ本体で出力される" {
    mkdir -p "$BATS_TEST_TMPDIR/gone"
    register_project "$BATS_TEST_TMPDIR/gone"
    rmdir "$BATS_TEST_TMPDIR/gone"
    run --separate-stderr _list
    [ "$status" -eq 0 ]
    [ "$output" = "$W/alpha"$'\n'"$W/zeta" ]
    # A worktree under ~/working of a repository elsewhere lists that repository.
    _repo "$BATS_TEST_TMPDIR/dotfiles"
    REPO=$(cd "$BATS_TEST_TMPDIR/dotfiles" && pwd -P)
    git -C "$REPO" worktree add -q "$W/dotfiles-wt" 2>/dev/null
    run --separate-stderr _list
    [ "$output" = "$W/alpha"$'\n'"$REPO"$'\n'"$W/zeta" ]
}

@test "--json は name・dir・registered・sessions を持つ配列を出力する" {
    register_project "$OUT"
    run --separate-stderr _list --json
    [ "$status" -eq 0 ]
    got=$(printf '%s' "$output" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), sort_keys=True))')
    want=$(python3 -c 'import json,sys; print(json.dumps([{"name":"monitoring","dir":sys.argv[1],"registered":True,"sessions":[]},{"name":"alpha","dir":sys.argv[2]+"/alpha","registered":False,"sessions":[]},{"name":"zeta","dir":sys.argv[2]+"/zeta","registered":False,"sessions":[]}], sort_keys=True))' "$OUT" "$W")
    [ "$got" = "$want" ]
}

@test "セッションは Navigator と同じく本体のプロジェクトに数えられ、登録した親のディレクトリには数えられない" {
    register_project "$W"
    other=$(mkdir -p "$BATS_TEST_TMPDIR/else/tool" && cd "$BATS_TEST_TMPDIR/else/tool" && pwd -P)
    save_metadata tower_s1 "" "$W/alpha-wt"
    save_metadata tower_s2 "" "$W/alpha"
    save_metadata tower_s3 "" "$other"
    run --separate-stderr _list --json
    [ "$status" -eq 0 ]
    got=$(printf '%s' "$output" | python3 -c 'import json,sys; print(" ".join(p["name"]+"="+",".join(sorted(p["sessions"])) for p in json.load(sys.stdin)))')
    [ "$got" = "${W##*/}= alpha=tower_s1,tower_s2 zeta= tool=tower_s3" ]
}

@test "help に project list の行があり、知らない引数は exit 2 で断られる" {
    run "$T" help
    [[ "$output" == *"project list"* ]]
    run --separate-stderr _list --bogus
    [ "$status" -eq 2 ]
}
