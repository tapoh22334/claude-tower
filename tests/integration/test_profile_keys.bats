#!/usr/bin/env bats
# p / P / Ctrl-P typed into a real Navigator list pane (value/012, REQ-012-019,
# 021 to 024). The list runs detached on its own servers.

load '../test_helper'

D=dddddddd-1111-4111-8111-111111111111
NAV="tower-test-pk-nav-$$"

setup() {
    export CLAUDE_TOWER_NAV_SOCKET="$NAV-${BATS_TEST_NUMBER}"
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-pk-ses-$$-${BATS_TEST_NUMBER}"
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    source_common
    setup_test_env
    mkdir -p "$BATS_TEST_TMPDIR/shop" "$CLAUDE_LIVE_SESSIONS_DIR"
    printf 'ANTHROPIC_MODEL=m\n' >"$CLAUDE_TOWER_PROFILE_DIR/deepseek.env"
    create_mock_metadata "tower_$D" "ledger work" >/dev/null
    create_mock_jsonl "-shop" "$D" "$BATS_TEST_TMPDIR/shop" >/dev/null
}

teardown() {
    teardown_test_env
}

_nav() { TMUX= tmux -L "$CLAUDE_TOWER_NAV_SOCKET" "$@"; }

_open_list() {
    env -u TOWER_TERM_COLS -u TOWER_TERM_LINES -u TMUX -u TMUX_PANE \
        tmux -L "$CLAUDE_TOWER_NAV_SOCKET" new-session -d -s list -x "${1:-80}" -y 24 \
        "bash '$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh'"
    _shown "ledger work"
}

# Wait up to 8 s for text on the list's screen; prints the screen.
_shown() {
    local i s=""
    for ((i = 0; i < 80; i++)); do
        s=$(_nav capture-pane -p -t list)
        [[ "$s" == *"$1"* ]] && break
        sleep 0.1
    done
    printf '%s\n' "$s"
    [[ -z "${SHOT_DIR:-}" ]] || printf '=== %s\n%s\n' "$BATS_TEST_DESCRIPTION | $1" "$s" >>"$SHOT_DIR/shots"
    [[ "$s" == *"$1"* ]]
}

@test "p on a dormant session marks its row and records the profile" {
    _open_list
    _nav send-keys -t list G
    sleep 0.3
    _nav send-keys -t list p
    _shown "Move this session to:  1 claude*  2 deepseek  Esc:cancel"
    _nav send-keys -t list 2
    _shown "[deepseek] ledger work"
    [ "$(cat "$CLAUDE_TOWER_METADATA_DIR/tower_$D.profile")" = deepseek ]
}

@test "p then Esc changes nothing" {
    _open_list
    _nav send-keys -t list G
    sleep 0.3
    _nav send-keys -t list p
    _shown "Move this session to:"
    _nav send-keys -t list Escape
    _shown "j/k:nav"
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$D.profile" ]
}

@test "p moves back to claude when the session's definition was removed" {
    rm "$CLAUDE_TOWER_PROFILE_DIR/deepseek.env"
    printf 'deepseek\n' >"$CLAUDE_TOWER_METADATA_DIR/tower_$D.profile"
    _open_list
    _nav send-keys -t list G
    sleep 0.3
    _nav send-keys -t list p
    _shown "Move this session to:  1 claude"
    _nav send-keys -t list 1
    _shown "Will start with claude"
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$D.profile" ]
}

@test "p on a project row explains itself; P sets the default shown in the header" {
    _open_list
    _nav send-keys -t list g
    sleep 0.3
    _nav send-keys -t list p
    _shown "p moves a session"
    _shown "j/k:nav"
    _nav send-keys -t list P
    _shown "New sessions use:  1 claude*  2 deepseek"
    _nav send-keys -t list 2
    _shown "new: deepseek"
    [ "$(cat "$CLAUDE_TOWER_PROFILE_DIR/default")" = deepseek ]
}

@test "Ctrl-P in the first-instruction prompt shows the next profile" {
    _open_list
    _nav send-keys -t list g
    sleep 0.3
    _nav send-keys -t list Enter
    _shown "^P:profile"
    _nav send-keys -t list C-p
    _shown "[deepseek]❯"
    _nav send-keys -t list Escape
}

@test "a 40-column list keeps the mark and one header row" {
    printf 'deepseek\n' >"$CLAUDE_TOWER_METADATA_DIR/tower_$D.profile"
    printf 'deepseek\n' >"$CLAUDE_TOWER_PROFILE_DIR/default"
    _open_list 40
    run _shown "[deepseek] ledger work"
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == *"new: deepseek"* ]]
}
