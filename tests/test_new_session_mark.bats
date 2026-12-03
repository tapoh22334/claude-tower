#!/usr/bin/env bats
# A session Tower created stays marked new (✚ left icon) until the person
# opens it once with i/Enter (#151). The mark is a file beside the session's
# metadata, so it survives a Navigator restart.

load 'test_helper'

setup() {
    source_common
    setup_test_env
}

teardown() {
    teardown_test_env
}

# --- metadata ---------------------------------------------------------------

@test "mark_session_new: a marked session reads as new" {
    save_metadata "tower_n1" "" "/tmp"
    mark_session_new "tower_n1"
    run is_session_new "tower_n1"
    [ "$status" -eq 0 ]
}

@test "is_session_new: save_metadata alone does not mark a session new" {
    # An adopted conversation and every session from before #151 has no key.
    save_metadata "tower_n2" "" "/tmp"
    run is_session_new "tower_n2"
    [ "$status" -ne 0 ]
}

@test "is_session_new: an unregistered session is not new" {
    run is_session_new "tower_nope"
    [ "$status" -ne 0 ]
}

@test "clear_session_new: clears the mark and leaves the metadata untouched" {
    save_metadata "tower_n3" "alias" "/tmp/x"
    record_live_id "tower_n3" "12345678-1234-4234-8234-123456789abc"
    local before
    before=$(cat "$TOWER_METADATA_DIR/tower_n3.meta")
    mark_session_new "tower_n3"
    [ "$(cat "$TOWER_METADATA_DIR/tower_n3.meta")" = "$before" ]
    clear_session_new "tower_n3"
    run is_session_new "tower_n3"
    [ "$status" -ne 0 ]
    [ "$(cat "$TOWER_METADATA_DIR/tower_n3.meta")" = "$before" ]
}

@test "delete_metadata: removes the new-session mark with the session" {
    save_metadata "tower_n4" "" "/tmp"
    mark_session_new "tower_n4"
    delete_metadata "tower_n4"
    [ ! -e "$TOWER_METADATA_DIR/tower_n4.new" ]
}

@test "mark_session_new: no metadata file means nothing is written" {
    mark_session_new "tower_ghost"
    [ ! -e "$TOWER_METADATA_DIR/tower_ghost.new" ]
}

# --- list rendering ----------------------------------------------------------

_run_nav() {
    run bash -c '
        export CLAUDE_TOWER_METADATA_DIR="'"$CLAUDE_TOWER_METADATA_DIR"'"
        export CLAUDE_PROJECTS_DIR="'"$CLAUDE_PROJECTS_DIR"'"
        export CLAUDE_TOWER_NAV_SOCKET="newmark-nav-$$"
        export CLAUDE_TOWER_SESSION_SOCKET="newmark-sess-$$"
        source "'"$PROJECT_ROOT"'/tmux-plugin/scripts/navigator-list.sh"
        set +e
        tput() { case "$1" in cols) echo 80 ;; lines) echo 24 ;; ed) printf "" ;; *) command tput "$@" 2>/dev/null ;; esac; }
        _session_label() { echo "t-${1#tower_}"; }
        _session_cwd() { echo "/proj/demo"; }
        mark_session_seen() { :; }
        init_session_seen() { :; }
        count_unregistered_processes_in_dir() { echo 0; }
        find_session_jsonl() { echo /dev/null; }
        count_active_subagents() { echo 0; }
        '"$1"'
        build_session_list
        printf "%s\n" "${SESSION_DISPLAYS[@]}" | sed -E "s/\x1b\[[0-9;?]*[a-zA-Z]//g"
    '
}

@test "build_session_list: a new idle session shows ✚" {
    _run_nav '
        list_all_sessions() { echo "tower_x:active"; }
        is_session_unread() { return 1; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✚ t-x"* ]]
}

@test "build_session_list: ✚ replaces the spinner of a new working session" {
    _run_nav '
        list_all_sessions() { echo "tower_x:busy"; }
        is_session_unread() { return 1; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✚ t-x"* ]]
    [[ "$output" != *"@@SPIN@@"* ]]
}

@test "build_session_list: ✚ replaces the • of a new session with output" {
    _run_nav '
        list_all_sessions() { echo "tower_x:active"; }
        is_session_unread() { return 0; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✚ t-x"* ]]
    [[ "$output" != *"• t-x"* ]]
}

@test "build_session_list: ✚ replaces ○ of a new session that went dormant" {
    _run_nav '
        list_all_sessions() { echo "tower_x:dormant"; }
        is_session_unread() { return 1; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✚ t-x"* ]]
}

@test "build_session_list: a new session still launching keeps ◐" {
    _run_nav '
        list_all_sessions() { echo "tower_x:starting"; }
        is_session_unread() { return 1; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"◐ t-x"* ]]
}

@test "build_session_list: a dead new session still shows ✗" {
    _run_nav '
        list_all_sessions() { echo "tower_x:dead"; }
        is_session_unread() { return 1; }
        is_session_new() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✗ t-x"* ]]
    [[ "$output" != *"✚"* ]]
}

@test "build_session_list: a session that is not new keeps its state icon" {
    _run_nav '
        list_all_sessions() { echo "tower_x:active"; }
        is_session_unread() { return 0; }
        is_session_new() { return 1; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"• t-x"* ]]
    [[ "$output" != *"✚"* ]]
}

# --- opening clears it -------------------------------------------------------

@test "focus_view: opening a live new session clears ✚" {
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh" 2>/dev/null || true
    save_metadata "tower_o1" "" "/tmp"
    mark_session_new "tower_o1"

    nav_tmux() { :; }
    session_tmux() { return 0; }
    nav_owns_state() { return 0; }
    get_nav_selected() { echo "tower_o1"; }

    focus_view
    run is_session_new "tower_o1"
    [ "$status" -ne 0 ]
}

@test "focus_view: a card for a row with no live session leaves ✚ alone" {
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh" 2>/dev/null || true
    save_metadata "tower_o2" "" "/tmp"
    mark_session_new "tower_o2"

    nav_tmux() { :; }
    session_tmux() { return 1; }
    nav_owns_state() { return 0; }
    get_nav_selected() { echo "tower_o2"; }

    focus_view
    run is_session_new "tower_o2"
    [ "$status" -eq 0 ]
}

# --- creation paths mark it --------------------------------------------------

_tmux_env() {
    TMUX_SOCK="newmark-$$-${BATS_TEST_NUMBER}"
    TMUX_DIR="$BATS_TEST_TMPDIR/tmux"
    mkdir -p "$TMUX_DIR"
    chmod 700 "$TMUX_DIR"
}

_kill_tmux() {
    TMUX= TMUX_TMPDIR="$TMUX_DIR" tmux -L "$TMUX_SOCK" kill-server 2>/dev/null || true
}

@test "tower add <dir>: the new session is marked new" {
    _tmux_env
    mkdir -p "$BATS_TEST_TMPDIR/work"
    run env -u TMUX -u TMUX_PANE \
        TMUX_TMPDIR="$TMUX_DIR" \
        CLAUDE_TOWER_SESSION_SOCKET="$TMUX_SOCK" \
        CLAUDE_TOWER_NAV_SOCKET="${TMUX_SOCK}-nav" \
        CLAUDE_TOWER_METADATA_DIR="$BATS_TEST_TMPDIR/meta" \
        CLAUDE_TOWER_PROGRAM="sleep 30" \
        bash "$PROJECT_ROOT/tmux-plugin/scripts/session-add.sh" "$BATS_TEST_TMPDIR/work" --print-id
    _kill_tmux
    [ "$status" -eq 0 ]
    local id="${lines[${#lines[@]}-1]}"
    [[ "$id" == tower_* ]]
    [ -f "$BATS_TEST_TMPDIR/meta/${id}.new" ]
}

@test "tower open <dir>: the new session is marked new" {
    mkdir -p "$BATS_TEST_TMPDIR/foo"
    run --separate-stderr env -u TMUX -u TMUX_PANE \
        "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" open "$BATS_TEST_TMPDIR/foo"
    [ "$status" -eq 0 ]
    run is_session_new "$output"
    [ "$status" -eq 0 ]
}

@test "copy_session: the copy is marked new, the source is not" {
    save_metadata "tower_src" "orig" "/tmp"
    get_display_state() { echo active; }
    live_claude_id() { echo "${1#tower_}"; }
    find_session_jsonl() { echo /dev/null; }
    get_session_cwd() { echo "$BATS_TEST_TMPDIR"; }
    start_claude_session() { :; }
    local id
    id=$(copy_session "tower_src")
    run is_session_new "$id"
    [ "$status" -eq 0 ]
    run is_session_new "tower_src"
    [ "$status" -ne 0 ]
}

@test "help: names ✚ and still fits 80x24" {
    run bash -c '
        export CLAUDE_TOWER_NAV_SOCKET="newmark-help-$$"
        export CLAUDE_TOWER_SESSION_SOCKET="newmark-help-s-$$"
        source "'"$PROJECT_ROOT"'/tmux-plugin/scripts/navigator-list.sh"
        clear() { :; }
        show_help </dev/null
    '
    [[ "$output" == *"✚ not opened yet"* ]]
    [ "$(printf "%s\n" "$output" | wc -l)" -lt 24 ]
    local max
    max=$(printf "%s\n" "$output" | sed -E "s/\x1b\[[0-9;?]*[a-zA-Z]//g" | LC_ALL=C.UTF-8 wc -L)
    [ "$max" -le 80 ]
}
