#!/usr/bin/env bats
# j/k keeps up with a held key (#205).
#
# A held j sends a key every 25-33 ms. Each key used to cost 45-70 ms on a
# loaded machine, almost all of it in forks (tput three times a frame, cat and
# chmod per selection write, a view redirect per row), so keys piled up and
# the cursor went on moving after the key was let go. These tests pin the
# pieces that fixed it: no external command per key, queued keys drawn in one
# frame, and a view that shows a card while the cursor moves.

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

setup() {
    source_common
    setup_test_env
}

teardown() {
    teardown_test_env
}

_fixture() {
    signal_view_update_async() { :; }
    _flush_pending_view_signal() { :; }
    nav_detach_view() { :; }
    TOWER_TERM_LINES=30
    TOWER_TERM_COLS=80
    tput() { return 1; }
    SESSION_IDS=("dir:/p/alpha" "tower_a1" "tower_a2" "tower_a3" "tower_a4")
    SESSION_DISPLAYS=("alpha ──" "a one" "a two" "a three" "a four")
    SESSION_DIRS=("/p/alpha" "/p/alpha" "/p/alpha" "/p/alpha" "/p/alpha")
    SESSION_HEADERS=()
    BROKEN_START=-1
    NAV_SEARCH_QUERY=""
    NAV_SEARCH_MSG=""
    set_nav_selected "tower_a1"
}

# ----------------------------------------------------------------------------
# No external command per key
# ----------------------------------------------------------------------------

@test "j/k: a move and the frame after it run no external command" {
    source "$NAV"
    _fixture
    # Warm the caches the way the first frame does.
    render_list 1 >/dev/null
    move_selection down 1 >/dev/null

    local log="$BATS_TEST_TMPDIR/execs"
    : >"$log"
    # With PATH empty every external command lands here instead of running.
    command_not_found_handle() { echo "$1" >>"$log"; return 127; }
    local saved_path="$PATH"
    PATH="/nonexistent"
    move_selection down 2 >/dev/null
    render_list "$NAV_NEW_INDEX" >/dev/null
    move_selection up "$NAV_NEW_INDEX" >/dev/null
    render_list "$NAV_NEW_INDEX" >/dev/null
    PATH="$saved_path"

    run cat "$log"
    [ "$output" = "" ]
    [ "$(get_nav_selected)" = "tower_a2" ]
}

@test "j/k: the selection write still works after the state dir is removed" {
    source "$NAV"
    _fixture
    rm -rf "$TOWER_NAV_STATE_DIR"
    set_nav_selected "tower_a3"
    [ "$(get_nav_selected)" = "tower_a3" ]
    run stat -c '%a' "$TOWER_NAV_STATE_DIR"
    [ "$output" = "700" ]
}

# ----------------------------------------------------------------------------
# Queued keys are drawn in one frame
# ----------------------------------------------------------------------------

@test "drain: every queued j/k is applied before the next frame" {
    source "$NAV"
    _fixture
    _drain_moves 1 < <(printf 'jjjk')
    [ "$NAV_NEW_INDEX" -eq 3 ]
    [ "$(get_nav_selected)" = "tower_a3" ]
    [ "$NAV_HAS_PENDING" -eq 0 ]
}

@test "drain: the first other key is kept for the loop, not lost" {
    source "$NAV"
    _fixture
    _drain_moves 1 < <(printf 'jjDj')
    [ "$NAV_NEW_INDEX" -eq 3 ]
    [ "$NAV_HAS_PENDING" -eq 1 ]
    [ "$NAV_PENDING_KEY" = "D" ]
}

@test "drain: Enter is kept as a pending key (it reads as the empty string)" {
    source "$NAV"
    _fixture
    _drain_moves 1 < <(printf 'j\n')
    [ "$NAV_NEW_INDEX" -eq 2 ]
    [ "$NAV_HAS_PENDING" -eq 1 ]
    [ "$NAV_PENDING_KEY" = "" ]
}

@test "drain: keys queued on a real terminal (canonical mode, echo off) are applied" {
    # The list's terminal is a pty with only echo turned off. `read -t 0`
    # sees nothing there until a newline; a pipe (the tests above) hides that.
    command -v python3 >/dev/null || skip "python3 needed to drive a pty"
    local script="$BATS_TEST_TMPDIR/drain.sh"
    cat >"$script" <<SCRIPT
source "$NAV" 2>/dev/null
signal_view_update_async() { :; }
signal_view_moved() { :; }
SESSION_IDS=(a b c d e f)
TOWER_NAV_PANE=""
stty -echo
IFS= read -rsn1 first
sleep 0.4
_drain_moves 0
echo "INDEX=\$NAV_NEW_INDEX PENDING=\$NAV_HAS_PENDING KEY=\$NAV_PENDING_KEY"
SCRIPT
    run python3 - "$script" <<'PY'
import os, pty, sys, time, select
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", sys.argv[1]])
time.sleep(0.3)
os.write(fd, b"j")
time.sleep(0.1)
os.write(fd, b"jjkjD")
out = b""
end = time.time() + 10
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try:
            chunk = os.read(fd, 1024)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
        if b"INDEX=" in out and out.rstrip().endswith(b"D"):
            break
print(out.decode(errors="replace"))
PY
    [[ "$output" == *"INDEX=2 PENDING=1 KEY=D"* ]]
}

@test "drain: nothing queued leaves the index where it was" {
    source "$NAV"
    _fixture
    _drain_moves 2 </dev/null
    [ "$NAV_NEW_INDEX" -eq 2 ]
    [ "$NAV_HAS_PENDING" -eq 0 ]
}

# ----------------------------------------------------------------------------
# Terminal size is cached between frames
# ----------------------------------------------------------------------------

@test "size: read once, then again only after it is marked stale" {
    source "$NAV"
    _fixture
    unset TOWER_TERM_LINES TOWER_TERM_COLS
    local calls="$BATS_TEST_TMPDIR/size-calls"
    : >"$calls"
    FAKE_COLS=70
    _term_cols() { echo x >>"$calls"; echo "$FAKE_COLS"; }
    _term_lines() { echo 20; }
    _nav_term_size_stale
    _nav_term_size
    _nav_term_size
    [ "$NAV_TERM_COLS" = "70" ]
    [ "$(wc -l <"$calls")" -eq 1 ]
    FAKE_COLS=100
    _nav_term_size_stale
    _nav_term_size
    [ "$NAV_TERM_COLS" = "100" ]
    [ "$(wc -l <"$calls")" -eq 2 ]
}

@test "size: TOWER_TERM_COLS / TOWER_TERM_LINES win over the cache" {
    source "$NAV"
    _fixture
    _nav_term_size
    TOWER_TERM_COLS=55
    _nav_term_size
    [ "$NAV_TERM_COLS" = "55" ]
}

# ----------------------------------------------------------------------------
# The view: a card while moving, the session once the cursor rests
# ----------------------------------------------------------------------------

@test "moving: a move makes the view think the cursor is moving, until it rests" {
    [[ -n "${EPOCHREALTIME:-}" ]] || skip "bash 4: no moving state"
    source "$NAV"
    _fixture
    move_selection down 1 >/dev/null
    view_selection_moving
    # Older than the settle time: at rest.
    _nav_now_us
    nav_mark_moved $((NAV_NOW_US - NAV_MOVE_SETTLE_US - 1))
    ! view_selection_moving
}

@test "moving: entering the view (focus_view) attaches it at once" {
    [[ -n "${EPOCHREALTIME:-}" ]] || skip "bash 4: no moving state"
    source "$NAV"
    _fixture
    nav_tmux() { :; }
    session_tmux() { return 1; }
    move_selection down 1 >/dev/null
    view_selection_moving
    focus_view
    ! view_selection_moving
}

@test "moving: the view is detached on the first move of a burst only" {
    [[ -n "${EPOCHREALTIME:-}" ]] || skip "bash 4: no moving state"
    source "$NAV"
    _fixture
    local log="$BATS_TEST_TMPDIR/detach"
    : >"$log"
    nav_detach_view() { echo detach >>"$log"; }
    signal_view_moved
    signal_view_moved
    signal_view_moved
    sleep 0.2
    [ "$(wc -l <"$log")" -eq 1 ]
    # A pause longer than the burst gap starts a new burst.
    signal_view_moved
    sleep 0.1
    [ "$(wc -l <"$log")" -eq 2 ]
}

@test "moving: once the cursor rests, the settle check runs once" {
    [[ -n "${EPOCHREALTIME:-}" ]] || skip "bash 4: no moving state"
    source "$NAV"
    _fixture
    local log="$BATS_TEST_TMPDIR/settle"
    : >"$log"
    nav_settle_view() { echo settle >>"$log"; }
    signal_view_moved
    _flush_view_settle
    sleep 0.1
    [ "$(wc -l <"$log")" -eq 0 ]
    _NAV_LAST_MOVE_US=$((_NAV_LAST_MOVE_US - NAV_SETTLE_CHECK_US))
    _flush_view_settle
    _flush_view_settle
    sleep 0.1
    [ "$(wc -l <"$log")" -eq 1 ]
}

@test "settle: a client on the wrong session is switched, the right one is left alone" {
    source "$NAV"
    _fixture
    local calls="$BATS_TEST_TMPDIR/calls"
    : >"$calls"
    nav_tmux() { echo "/dev/pts/view"; }
    CLIENT_SESSION="tower_a1"
    session_tmux() {
        case "$1" in
            list-clients) echo "/dev/pts/other tower_a4"; echo "/dev/pts/view $CLIENT_SESSION" ;;
            *) echo "$1" >>"$calls" ;;
        esac
    }
    nav_redirect_view() { echo redirect >>"$calls"; }
    set_nav_selected "tower_a1"
    nav_settle_view
    [ "$(cat "$calls")" = "" ]
    set_nav_selected "tower_a2"
    nav_settle_view
    [ "$(cat "$calls")" = "redirect" ]
}

@test "view: the moving card names the row, from its metadata" {
    set +euo pipefail
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-view.sh" 2>/dev/null
    set -euo pipefail
    save_metadata "tower_mv1" "fix the login bug" "/p/alpha"
    run show_moving_card "tower_mv1"
    [[ "$output" == *"fix the login bug"* ]]
    [[ "$output" == *"/p/alpha"* ]]
    run show_moving_card "dir:/p/beta"
    [[ "$output" == *"beta"* ]]
}
