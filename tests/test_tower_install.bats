#!/usr/bin/env bats
# `make install` puts the tower CLI on PATH as a symlink (#190). The link used
# to be hand-made to tmux-plugin/bin/tower, a path that never existed, and the
# CLI could not run through a link anyway: it looked for ../lib next to the
# link. These pin both: the target `make install` names must exist, and the
# CLI must work when called through a link.

load 'test_helper'

setup() {
    source_common
    setup_test_env
    BIN="$BATS_TEST_TMPDIR/bin"
}

teardown() {
    teardown_test_env
}

@test "install: links BINDIR/tower to the plugin's CLI and it runs" {
    run make -s -C "$PROJECT_ROOT" install PLUGIN_DIR="$PROJECT_ROOT" BINDIR="$BIN"
    [ "$status" -eq 0 ]
    [ -L "$BIN/tower" ]
    [ -x "$(readlink "$BIN/tower")" ]
    run "$BIN/tower" help
    [ "$status" -eq 0 ]
    [[ "$output" == *"claude-tower"* ]]
}

@test "install: the CLI works through a chain of relative links" {
    mkdir -p "$BIN" "$BATS_TEST_TMPDIR/other"
    ln -s "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" "$BATS_TEST_TMPDIR/other/tower"
    ln -s ../other/tower "$BIN/tower"
    run "$BIN/tower" list --long
    [ "$status" -eq 0 ]
}

@test "install: a missing CLI fails and leaves no dangling link" {
    run make -s -C "$PROJECT_ROOT" install PLUGIN_DIR="$BATS_TEST_TMPDIR/nowhere" BINDIR="$BIN"
    [ "$status" -ne 0 ]
    [[ "$output" == *"not found"* ]]
    [ ! -e "$BIN/tower" ] && [ ! -L "$BIN/tower" ]
}

@test "install: tower rm is an alias for delete" {
    TOWER_QUIET_ERRORS=1 run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" rm
    [[ "$output" != *"Unknown command"* ]]
    [[ "$output" == *"Session ID is required"* ]]
}
