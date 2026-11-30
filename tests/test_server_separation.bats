#!/usr/bin/env bats
# Unit tests for server separation ensuring tower sessions
# are created/accessed on the dedicated session server (-L claude-tower-sessions)
# not the Navigator server or user's default server

load 'test_helper'

setup() {
    source_common
}

# ============================================================================
# session_exists tests
# ============================================================================

@test "session_exists: function exists" {
    run type session_exists
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "session_exists: uses session_tmux helper" {
    local func_def
    func_def=$(declare -f session_exists)

    [[ "$func_def" == *"session_tmux"* ]]
}

# ============================================================================
# get_session_state tests
# ============================================================================

@test "get_session_state: function exists" {
    run type get_session_state
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "get_session_state: uses session_tmux for has-session" {
    local func_def
    func_def=$(declare -f get_session_state)

    # The function uses session_tmux has-session for reliable existence check
    [[ "$func_def" == *"session_tmux has-session"* ]]
}

# Note: get_session_state no longer uses capture-pane or display-message

# ============================================================================
# start_claude_session tests
# ============================================================================

@test "start_claude_session: function exists" {
    run type start_claude_session
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "start_claude_session: uses session_tmux for new-session" {
    local func_def
    func_def=$(declare -f start_claude_session)

    [[ "$func_def" == *"session_tmux new-session"* ]]
}

@test "start_claude_session: uses session_tmux for send-keys" {
    local func_def
    # The typing moved to _type_claude_command so it can run in the
    # background (#138); start_claude_session calls it.
    func_def=$(declare -f start_claude_session)
    [[ "$func_def" == *"_type_claude_command"* ]]
    func_def=$(declare -f _type_claude_command)
    [[ "$func_def" == *"session_tmux send-keys"* ]]
}

# ============================================================================
# delete_session tests
# ============================================================================

@test "delete_session: function exists" {
    run type delete_session
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "delete_session: uses session_tmux for kill-session" {
    local func_def
    func_def=$(declare -f delete_session)

    [[ "$func_def" == *"session_tmux kill-session"* ]]
}

# ============================================================================
# restart_session tests
# ============================================================================

@test "restart_session: function exists" {
    run type restart_session
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "restart_session: uses session_tmux for send-keys" {
    local func_def
    func_def=$(declare -f restart_session)

    [[ "$func_def" == *"session_tmux send-keys"* ]]
}

# ============================================================================
# send_to_session tests
# ============================================================================

@test "send_to_session: function exists" {
    run type send_to_session
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "send_to_session: uses session_tmux for send-keys" {
    local func_def
    func_def=$(declare -f send_to_session)

    [[ "$func_def" == *"session_tmux send-keys"* ]]
}

# ============================================================================
# list_all_sessions tests
# ============================================================================

@test "list_all_sessions: function exists" {
    run type list_all_sessions
    [ "$status" -eq 0 ]
    [[ "$output" == *"function"* ]]
}

@test "list_all_session_ids: uses session_tmux for list-sessions" {
    # list_all_sessions enumerates through it.
    local func_def
    func_def=$(declare -f list_all_session_ids)

    [[ "$func_def" == *"session_tmux list-sessions"* ]]
}

# ============================================================================
# Navigator script tests
# ============================================================================

@test "navigator.sh: get_first_tower_session uses session_tmux" {
    local script="$PROJECT_ROOT/tmux-plugin/scripts/navigator.sh"

    run grep "get_first_tower_session" "$script"
    [ "$status" -eq 0 ]

    run grep "session_tmux list-sessions" "$script"
    [ "$status" -eq 0 ]
}

@test "navigator.sh: count_tower_sessions uses session_tmux" {
    local script="$PROJECT_ROOT/tmux-plugin/scripts/navigator.sh"

    run grep "count_tower_sessions" "$script"
    [ "$status" -eq 0 ]

    # Verify the function uses session_tmux
    run grep -A2 "^count_tower_sessions()" "$script"
    [[ "$output" == *"session_tmux"* ]]
}

@test "navigator.sh: full_attach uses session server attach" {
    local script="$PROJECT_ROOT/tmux-plugin/scripts/navigator.sh"

    # Check for session server attach pattern
    run grep "TOWER_SESSION_SOCKET" "$script"
    [ "$status" -eq 0 ]
}

@test "nav-actions.sh: the view switch and quit list sessions on the session server" {
    # (This test used to be named after build_session_list, which never
    # called tmux itself — it reaches the server through list_all_sessions
    # in common.sh. The literal it greps for lives in _switch_to_view and
    # quit_navigator.)
    local script="$PROJECT_ROOT/tmux-plugin/lib/nav/nav-actions.sh"
    run grep "session_tmux list-sessions" "$script"
    [ "$status" -eq 0 ]
}

@test "session_tmux: helper function exists and uses session socket" {
    run type session_tmux
    [ "$status" -eq 0 ]

    local func_def
    func_def=$(declare -f session_tmux)

    # Should use TOWER_SESSION_SOCKET
    [[ "$func_def" == *"TOWER_SESSION_SOCKET"* ]]
}
