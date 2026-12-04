#!/usr/bin/env bats
# Tower passes instructions to its own child scripts through TOWER_* variables
# (TOWER_START_DETACH, TOWER_NAV_PANE, ...). When one of those children was the
# first to touch the session server, the server kept them as its global
# environment and every pane inherited them: `tower` commands and the test
# suite run inside a session then behaved as if the caller had asked for a
# detached start (#167). The same trap as #165, with Tower's own variables.

load 'test_helper'

setup() {
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-twenv-$$-${BATS_TEST_NUMBER}"
    setup_test_env
    mkdir -p "$BATS_TEST_TMPDIR/work"
}

teardown() {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" kill-server 2>/dev/null || true
    teardown_test_env
}

SID=tower_33333333-3333-4333-8333-333333333333

_global_env() {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" show-environment -g 2>/dev/null
}

_pane_env() {
    local pid
    pid=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" display -p -t "$SID" '#{pane_pid}')
    tr '\0' '\n' <"/proc/$pid/environ"
}

_start_from() {
    run env "$@" CLAUDE_TOWER_PROGRAM="sleep 30" bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        _wait_for_shell_ready() { :; }
        handle_success() { :; }
        handle_info() { :; }
        start_claude_session '"$SID"' "'"$BATS_TEST_TMPDIR"'/work" new
        echo "rc=$?"
    '
}

@test "tower env: a server started by a Tower script does not keep Tower's control variables" {
    _start_from TOWER_START_DETACH=1 TOWER_NAV_PANE=%1 TOWER_QUIET_ERRORS=1 \
        TOWER_ADD_DEFAULT_DIR=/x TOWER_TERM_COLS=99 TOWER_TERM_LINES=9 TOWER_TTY=/dev/null \
        CLAUDE_TOWER_MARK=kept
    [[ "$output" == *"rc=0"* ]]
    local g p
    g=$(_global_env)
    [[ "$g" != *TOWER_START_DETACH=* ]]
    [[ "$g" != *TOWER_NAV_PANE=* ]]
    [[ "$g" != *TOWER_QUIET_ERRORS=* ]]
    [[ "$g" != *TOWER_ADD_DEFAULT_DIR=* ]]
    [[ "$g" != *TOWER_TERM_COLS=* ]]
    [[ "$g" != *TOWER_TERM_LINES=* ]]
    [[ "$g" != *TOWER_TTY=* ]]
    [[ "$g" == *"CLAUDE_TOWER_MARK=kept"* ]]
    p=$(_pane_env)
    [[ "$p" != *TOWER_START_DETACH=* ]]
    [[ "$p" != *TOWER_NAV_PANE=* ]]
}

@test "tower env: a server that already holds Tower's control variables loses them" {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" new-session -d -s seed
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g TOWER_START_DETACH 1
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g TOWER_NAV_PANE %1
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g TOWER_FINDER sk
    _start_from
    [[ "$output" == *"rc=0"* ]]
    local g p
    g=$(_global_env)
    [[ "$g" != *TOWER_START_DETACH=* ]]
    [[ "$g" != *TOWER_NAV_PANE=* ]]
    p=$(_pane_env)
    [[ "$p" != *TOWER_START_DETACH=* ]]
    [[ "$p" != *TOWER_NAV_PANE=* ]]
    # A user's own setting is not a control variable and stays.
    [[ "$p" == *"TOWER_FINDER=sk"* ]]
}

@test "tower env: a user's own TOWER_ settings still reach the pane" {
    _start_from TOWER_FINDER=sk TOWER_PROJECTS_DIR=/p
    [[ "$output" == *"rc=0"* ]]
    local p
    p=$(_pane_env)
    [[ "$p" == *"TOWER_FINDER=sk"* ]]
    [[ "$p" == *"TOWER_PROJECTS_DIR=/p"* ]]
}

@test "tower env: the test helper drops the caller's TOWER_ variables" {
    run env TOWER_START_DETACH=1 TOWER_NAV_PANE=%1 TOWER_QUIET_ERRORS=1 TOWER_FINDER=sk \
        TOWER_TERM_COLS=200 bash -c '
        source "'"$PROJECT_ROOT"'/tests/test_helper.bash"
        echo "detach=${TOWER_START_DETACH-unset} pane=${TOWER_NAV_PANE-unset}"
        echo "quiet=${TOWER_QUIET_ERRORS-unset} finder=${TOWER_FINDER-unset}"
        echo "cols=${TOWER_TERM_COLS-unset}"
    '
    [[ "$output" == *"detach=unset pane=unset"* ]]
    [[ "$output" == *"quiet=unset finder=unset"* ]]
    [[ "$output" == *"cols=80"* ]]
}
