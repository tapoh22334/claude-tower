#!/usr/bin/env bats
# The project view follows the cursor when the list is longer than the pane
# (#83): the real list loop in a tmux pane on the per-run test sockets, driven
# by real keys and read off the screen.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

setup() {
    export TOWER_TERM_COLS="" TOWER_TERM_LINES=""
    unset TOWER_TERM_COLS TOWER_TERM_LINES
    export CLAUDE_TOWER_PROGRAM="sleep 60"
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    unset TMUX TMUX_PANE
    ALPHA="$BATS_TEST_TMPDIR/w/alpha"
    BETA="$BATS_TEST_TMPDIR/w/beta"
    mkdir -p "$ALPHA" "$BETA"
    ALPHA=$(cd "$ALPHA" && pwd -P)
    BETA=$(cd "$BETA" && pwd -P)
    local i
    for i in 1 2 3 4 5 6 7 8 9; do
        _session "tower_aaaaaaa$i-0000-4000-8000-00000000000$i" "apple $i" "$ALPHA"
        _session "tower_bbbbbbb$i-0000-4000-8000-00000000000$i" "berry $i" "$BETA"
    done
}

teardown() {
    teardown_test_env
}

# A dormant session $1 named $2 in directory $3.
_session() {
    create_mock_metadata "$1" "$2"
    create_mock_jsonl "${3//\//-}" "${1#tower_}" "$3" >/dev/null
}

_nav_open() {
    nav_tmux new-session -d -s "$TOWER_NAV_SESSION" -x 80 -y 12 "$NAV"
    _wait _shows "alpha ─"
}
_screen() { nav_tmux capture-pane -p -t "=$TOWER_NAV_SESSION:"; }
_key() { nav_tmux send-keys -t "=$TOWER_NAV_SESSION:" "$@"; }
_shows() { [[ "$(_screen)" == *"$1"* ]]; }
_hides() { ! _shows "$1"; }
# The row in reverse video below the tab line; empty when it is off screen.
_cursor() {
    nav_tmux capture-pane -e -p -t "=$TOWER_NAV_SESSION:" | sed 1,2d | grep $'\033\[7m' |
        sed -E $'s/\033\\[[0-9;]*m//g; s/^ *//; s/ *$//' || true
}
_cursor_is() { [[ "$(_cursor)" == *"$1"* ]]; }
_cursor_left() { [[ -n "$(_cursor)" && "$(_cursor)" != "$1" ]]; }
# Wait up to 10 seconds until the command holds.
_wait() {
    local i
    for ((i = 0; i < 100; i++)); do
        "$@" && return 0
        sleep 0.1
    done
    echo "never held: $*; cursor [$(_cursor)]"
    _screen
    return 1
}
# The frame is whole: the header has not scrolled off, the key list is there.
_whole() {
    local s
    s=$(_screen)
    [[ "$s" == "Sessions"* && "$s" == *"j/k:nav"* ]]
}

_walk_whole_list() {
    local i at first
    _nav_open
    _key g
    _wait _cursor_is "alpha"
    first=$(_cursor)
    # Down over all 20 rows, one key at a time, and round to the first.
    for ((i = 0; i < 20; i++)); do
        at=$(_cursor)
        _key j
        _wait _cursor_left "$at"
        _wait _whole
    done
    _wait _cursor_is "$first"
    # And up.
    for ((i = 0; i < 20; i++)); do
        at=$(_cursor)
        _key k
        _wait _cursor_left "$at"
        _wait _whole
    done
    _wait _cursor_is "$first"
}

@test "project view: j and k keep the cursor's row on the screen, on every row" {
    _walk_whole_list
}

@test "project view: j and k keep the cursor's row on the screen, with groups too" {
    "$T" group new "Zebra" --conductor "tower_aaaaaaa1-0000-4000-8000-000000000001" >/dev/null 2>&1
    _walk_whole_list
}

@test "project view: g, G and the search keys bring their row onto the screen" {
    _nav_open
    _key g
    _wait _cursor_is "alpha"
    _key G
    _wait _cursor_is "berry"
    # The rows above are counted, and the first row names their project.
    _wait _shows " above"
    _wait _hides " below"
    [[ "$(_screen | sed -n 3p)" == "beta ─"* ]]
    _wait _whole
    _key g
    _wait _cursor_is "alpha"
    _wait _shows " below"
    _wait _hides " above"
    _wait _whole
    # A match far below, then the next ones round the end, and back.
    _key / berry Enter
    _wait _cursor_is "berry"
    local i at
    for ((i = 0; i < 9; i++)); do
        at=$(_cursor)
        _key n
        _wait _cursor_left "$at"
    done
    for ((i = 0; i < 9; i++)); do
        at=$(_cursor)
        _key N
        _wait _cursor_left "$at"
    done
}

@test "project view: the cursor's row is in reverse video to the end of its title" {
    _nav_open
    _key g
    _wait _cursor_is "alpha"
    _key j
    _wait _cursor_is "apple"
    local row
    row=$(nav_tmux capture-pane -e -p -t "=$TOWER_NAV_SESSION:" | sed 1,2d | grep $'\033\[7m')
    # No colour change between the start of the reverse video and the title.
    [[ "${row#*$'\033[7m'}" =~ ^[^$'\033']*apple ]]
}

@test "project view: every heading drawn has a row under it, at every scroll position" {
    _nav_open
    _key g
    _wait _cursor_is "alpha"
    local i at
    for ((i = 0; i < 19; i++)); do
        at=$(_cursor)
        _key j
        _wait _cursor_left "$at"
        _wait _shows "j/k:nav"
        run _screen
        [[ "$output" != *"alpha ─"*$'─\nbeta ─'* ]]
    done
}

@test "project view: in the middle, the rows hidden above and below are both counted" {
    _nav_open
    _key g
    _wait _cursor_is "alpha"
    local i at
    for ((i = 0; i < 9; i++)); do
        at=$(_cursor)
        _key j
        _wait _cursor_left "$at"
    done
    local s re='\+([0-9]+) above, \+([0-9]+) below'
    s=$(_screen)
    echo "$s"
    [[ "$s" =~ $re ]]
    # With the sessions on the screen they make all 18.
    [ $((BASH_REMATCH[1] + BASH_REMATCH[2] + $(grep -c 'apple\|berry' <<<"$s"))) -eq 18 ]
}
