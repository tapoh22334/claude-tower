#!/usr/bin/env bats
# Profile environment isolation (value/012-provider-profiles, D1/D5).
#
# A profile's values must reach the claude it starts and nothing else: not
# tmux's stored environment, not the screen, not the log, not process
# arguments, not Tower's metadata. A session started from inside a profile
# session must not inherit that profile's variables.

load 'test_helper'

setup() {
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-prof-$$-${BATS_TEST_NUMBER}"
    setup_test_env
    mkdir -p "$BATS_TEST_TMPDIR/work" "$BATS_TEST_TMPDIR/bin"
    # A fake claude that records the environment and arguments it was given,
    # then stays alive so the pane keeps a process to observe.
    cat >"$BATS_TEST_TMPDIR/bin/claude" <<EOF
#!/usr/bin/env bash
{
    # Only the profile's variables: the whole environment would put the real
    # values of whoever runs the tests into the file.
    env | grep '^ANTHROPIC_' | sort
    printf 'ARGS:'
    printf ' <%s>' "\$@"
    printf '\n'
} >"$BATS_TEST_TMPDIR/record"
exec sleep 30
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/claude"
}

teardown() {
    TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" kill-server 2>/dev/null || true
    teardown_test_env
}

_wait_record() {
    local i
    for ((i = 0; i < 50; i++)); do
        [[ -s "$BATS_TEST_TMPDIR/record" ]] && return 0
        sleep 0.1
    done
    return 1
}

@test "profile env: a profile's variables reach claude and nothing else" {
    local key="$BATS_TEST_TMPDIR/key"
    printf 'marker-secret-98765\n' >"$key"
    mkdir -p "$CLAUDE_TOWER_PROFILE_DIR"
    cat >"$CLAUDE_TOWER_PROFILE_DIR/deepseek.env" <<EOF
ANTHROPIC_BASE_URL=https://api.example.com/anthropic
ANTHROPIC_AUTH_TOKEN=@file:$key
ANTHROPIC_MODEL=deepseek-chat
EOF

    local SID=tower_22222222-2222-4222-8222-222222222222
    run env -u ANTHROPIC_AUTH_TOKEN -u ANTHROPIC_API_KEY -u ANTHROPIC_BASE_URL \
        -u ANTHROPIC_CUSTOM_HEADERS -u ANTHROPIC_MODEL \
        PATH="$BATS_TEST_TMPDIR/bin:$PATH" CLAUDE_TOWER_PROGRAM=claude bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        _wait_for_shell_ready() { :; }
        handle_success() { :; }
        handle_info() { :; }
        start_claude_session "'"$SID"'" "'"$BATS_TEST_TMPDIR"'/work" new "" "" deepseek
        echo "rc=$?"
    '
    [[ "$output" == *"rc=0"* ]]

    # The value reached claude ...
    _wait_record
    grep -q 'marker-secret-98765' "$BATS_TEST_TMPDIR/record"
    # ... and the arguments claude was given carry the profile name, not the value.
    [[ "$(grep '^ARGS:' "$BATS_TEST_TMPDIR/record")" != *marker-secret-98765* ]]

    # Nowhere else: tmux's stored environment, the screen, the log, metadata.
    local g
    g=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" show-environment -g 2>/dev/null)
    [[ "$g" != *marker-secret-98765* ]]
    local screen
    screen=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" capture-pane -p -t "$SID" 2>/dev/null)
    [[ "$screen" == *profile-exec.sh* ]]
    [[ "$screen" != *marker-secret-98765* ]]
    [[ ! -s "$CLAUDE_TOWER_METADATA_DIR/tower.log" ]] || ! grep -q marker-secret-98765 "$CLAUDE_TOWER_METADATA_DIR/tower.log"
    ! grep -rq marker-secret-98765 "$CLAUDE_TOWER_METADATA_DIR"
}

@test "profile env: a session started from a profile session does not inherit its variables" {
    local SID=tower_33333333-3333-4333-8333-333333333333
    run env -u ANTHROPIC_AUTH_TOKEN -u ANTHROPIC_CUSTOM_HEADERS -u ANTHROPIC_MODEL \
        CLAUDE_TOWER_PROFILE=deepseek \
        CLAUDE_TOWER_PROFILE_VARS='ANTHROPIC_BASE_URL ANTHROPIC_API_KEY' \
        ANTHROPIC_BASE_URL=https://api.example.com/anthropic \
        ANTHROPIC_API_KEY=marker-leak-12345 \
        CLAUDE_TOWER_PROGRAM='sleep 30' \
        bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        _wait_for_shell_ready() { :; }
        handle_success() { :; }
        handle_info() { :; }
        start_claude_session "'"$SID"'" "'"$BATS_TEST_TMPDIR"'/work" new
        echo "rc=$?"
    '
    [[ "$output" == *"rc=0"* ]]

    local g
    g=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" show-environment -g 2>/dev/null)
    [[ "$g" != *marker-leak-12345* ]]
    [[ "$g" != *ANTHROPIC_BASE_URL=* ]]
    [[ "$g" != *CLAUDE_TOWER_PROFILE=* ]]
    [[ "$g" != *CLAUDE_TOWER_PROFILE_VARS=* ]]
    local pid p
    pid=$(TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" display -p -t "$SID" '#{pane_pid}' 2>/dev/null)
    p=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null)
    [[ "$p" != *marker-leak-12345* ]]
}
