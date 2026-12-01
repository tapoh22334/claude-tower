#!/usr/bin/env bats
# `tower list --long` / `--state` and `tower restore ID...` (#142): the pieces
# a non-interactive Claude composes for "rename every session" and "restore
# every session" — one command per call, no pipes.

bats_require_minimum_version 1.5.0
load 'test_helper'

A="aaaaaaaa-0000-4000-8000-000000000001"
B="bbbbbbbb-0000-4000-8000-000000000002"
C="cccccccc-0000-4000-8000-000000000003"

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    TOWER="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
    WORK="$CLAUDE_TOWER_TEST_ROOT/work"
    mkdir -p "$WORK"
    # A and B dormant (transcript, directory present); C dead (directory gone)
    create_mock_metadata "tower_$A" "音ライブラリ - 録音から抽出"
    create_mock_metadata "tower_$B"
    create_mock_metadata "tower_$C"
    TA=$(create_mock_jsonl s "$A" "$WORK")
    TB=$(create_mock_jsonl s "$B" "$WORK")
    create_mock_jsonl s "$C" "$CLAUDE_TOWER_TEST_ROOT/gone" >/dev/null
    printf '{"type":"user","cwd":"%s","message":{"role":"user","content":"録音を整理したい"}}\n' "$WORK" >"$TA.tmp"
    cat "$TA" >>"$TA.tmp" && mv "$TA.tmp" "$TA"
}

teardown() {
    teardown_test_env
}

@test "list --long: one tab-separated line per session: id, state, name, title, dir, transcript" {
    run --separate-stderr "$TOWER" list --long
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 3 ]
    local line
    line=$(printf '%s\n' "${lines[@]}" | grep "^tower_$A")
    IFS=$'\t' read -r id state name title dir transcript <<<"$line"
    [ "$id" = "tower_$A" ]
    [ "$state" = dormant ]
    [ "$name" = "音ライブラリ - 録音から抽出" ]
    [ "$title" = "録音を整理したい" ]
    [ "$dir" = "$WORK" ]
    [ "$transcript" = "$TA" ]
    # every line has exactly six fields, even with an empty name
    for line in "${lines[@]}"; do
        [ "$(awk -F'\t' '{print NF}' <<<"$line")" -eq 6 ]
    done
}

@test "list --state dormant: prints only the dormant ids, one per line" {
    run --separate-stderr "$TOWER" list --state dormant
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "${lines[@]}" | sort | tr '\n' ' ')" = "tower_$A tower_$B " ]
}

@test "list --state combines with --long" {
    run --separate-stderr "$TOWER" list --long --state dead
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == "tower_$C"$'\t'dead$'\t'* ]]
}

@test "list --state with an unknown state is a usage error" {
    run "$TOWER" list --state sleeping
    [ "$status" -eq 2 ]
}

@test "list with no option keeps the old pretty output" {
    run --separate-stderr "$TOWER" list
    [ "$status" -eq 0 ]
    [[ "$output" != *$'\t'* ]]
    [[ "$output" == *"$A"* ]]
}

@test "restore ID ID: restores every id given" {
    run "$TOWER" restore "tower_$A" "$B"
    [ "$status" -eq 0 ]
    session_tmux has-session -t "tower_$A"
    session_tmux has-session -t "tower_$B"
}

@test "restore: one id failing does not stop the rest, and the exit says so" {
    run "$TOWER" restore "tower_$C" "tower_$A"
    [ "$status" -eq 1 ]
    session_tmux has-session -t "tower_$A"
    ! session_tmux has-session -t "tower_$C"
}

@test "restore: an id that is already active is skipped, not counted as a failure" {
    run "$TOWER" restore "tower_$A"
    [ "$status" -eq 0 ]
    run "$TOWER" restore "tower_$A" "tower_$B"
    [ "$status" -eq 0 ]
    session_tmux has-session -t "tower_$B"
}
