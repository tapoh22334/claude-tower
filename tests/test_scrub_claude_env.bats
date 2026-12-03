#!/usr/bin/env bats
# A tmux server keeps the environment of whoever started it as its global
# environment, and every pane it creates inherits that. When the session
# server was started from inside a Claude Code session, CLAUDECODE,
# CLAUDE_CODE_ENTRYPOINT=sdk-cli, CLAUDE_CODE_CHILD_SESSION=1 and the dead
# session's ids reached every claude Tower started afterwards. Those claudes
# took themselves for SDK child sessions and withheld the Artifact tool (#165).

load 'test_helper'

setup() {
    # A socket of this test's own, so a parallel run cannot share it.
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-scrub-$$-${BATS_TEST_NUMBER}"
    setup_test_env
    mkdir -p "$BATS_TEST_TMPDIR/work"
}

teardown() {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" kill-server 2>/dev/null || true
    teardown_test_env
}

SID=tower_22222222-2222-4222-8222-222222222222

_global_env() {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" show-environment -g 2>/dev/null
}

# The environment the new pane's shell actually started with.
_pane_env() {
    local pid
    pid=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" display -p -t "$SID" '#{pane_pid}')
    tr '\0' '\n' <"/proc/$pid/environ"
}

_start_from() {
    # $@: extra environment of the caller (as NAME=value words)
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

@test "scrub: a server started from inside a Claude session does not keep its variables" {
    _start_from CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=sdk-cli CLAUDE_CODE_CHILD_SESSION=1 \
        CLAUDE_CODE_SESSION_ID=dead CLAUDE_PID=1 CLAUDE_EFFORT=medium CLAUDE_TOWER_MARK=kept
    [[ "$output" == *"rc=0"* ]]
    local g
    g=$(_global_env)
    [[ "$g" != *CLAUDECODE=* ]]
    [[ "$g" != *CLAUDE_CODE_* ]]
    [[ "$g" != *CLAUDE_PID=* ]]
    [[ "$g" != *CLAUDE_EFFORT=* ]]
    [[ "$g" == *"CLAUDE_TOWER_MARK=kept"* ]]
}

@test "scrub: a server that already holds Claude variables loses them before a session is made" {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" new-session -d -s seed
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g CLAUDECODE 1
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g CLAUDE_CODE_ENTRYPOINT sdk-cli
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g CLAUDE_CODE_CHILD_SESSION 1
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g CLAUDE_TOWER_DIR /keep
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g GIT_EDITOR true
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" set-environment -g AI_AGENT claude-code
    _start_from
    [[ "$output" == *"rc=0"* ]]
    local g p
    g=$(_global_env)
    [[ "$g" != *CLAUDECODE=* ]]
    [[ "$g" != *CLAUDE_CODE_* ]]
    [[ "$g" == *"CLAUDE_TOWER_DIR=/keep"* ]]
    p=$(_pane_env)
    [[ "$p" != *CLAUDECODE=* ]]
    [[ "$p" != *CLAUDE_CODE_ENTRYPOINT=* ]]
    [[ "$p" != *CLAUDE_CODE_CHILD_SESSION=* ]]
    [[ "$p" == *"CLAUDE_TOWER_DIR=/keep"* ]]
    [[ "$p" != *GIT_EDITOR=* ]]
    [[ "$p" != *AI_AGENT=* ]]
}

@test "scrub: Claude's Bash tool variables are dropped along with CLAUDECODE" {
    _start_from CLAUDECODE=1 GIT_EDITOR=true AI_AGENT=claude-code COREPACK_ENABLE_AUTO_PIN=0
    [[ "$output" == *"rc=0"* ]]
    local g
    g=$(_global_env)
    [[ "$g" != *GIT_EDITOR=* ]]
    [[ "$g" != *AI_AGENT=* ]]
    [[ "$g" != *COREPACK_ENABLE_AUTO_PIN=* ]]
}

@test "scrub: a user's own GIT_EDITOR, outside Claude, reaches the pane" {
    _start_from -u CLAUDECODE -u AI_AGENT GIT_EDITOR=vim
    [[ "$output" == *"rc=0"* ]]
    local p
    p=$(_pane_env)
    [[ "$p" == *"GIT_EDITOR=vim"* ]]
}

@test "scrub: the user's own variables outside Claude's set still reach the pane" {
    _start_from CLAUDE_CONFIG_DIR=/cfg ANTHROPIC_MODEL=m
    [[ "$output" == *"rc=0"* ]]
    local p
    p=$(_pane_env)
    [[ "$p" == *"CLAUDE_CONFIG_DIR=/cfg"* ]]
    [[ "$p" == *"ANTHROPIC_MODEL=m"* ]]
}
