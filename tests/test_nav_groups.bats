#!/usr/bin/env bats
# lib/nav/nav-groups.sh (#239): how the group view is laid out and scrolled,
# below the scenarios of test_acceptance_011_nav.bats.

load 'test_helper'

setup() {
    source_common
    setup_test_env
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh" 2>/dev/null || true
    set +e
    NAV_GROUP_W=72
    NAV_BADGE_W=0
}

teardown() { teardown_test_env; }

@test "scroll: the first row drawn is the heading of the rows under it" {
    # Headings on lines 0 and 5; ten lines, four of them drawn.
    NAV_LINE_HEAD=(0 0 0 0 0 5 5 5 5 5)
    NAV_SCROLL_TOP=0
    _scroll_window 10 4 1
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "0 -1" ]
    _scroll_window 10 4 4
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "1 0" ]
    # The cursor is in the second group; the top row still belongs to the first.
    _scroll_window 10 4 6
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "3 0" ]
    _scroll_window 10 4 9
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "6 5" ]
    # Going up onto the pinned row makes room for the cursor.
    _scroll_window 10 4 6
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "5 -1" ]
}

@test "scroll: a heading with none of its rows on the screen is not kept at the top" {
    set -e # setup turns it off, and only the last check would count
    # Line 4 is the last row of the first group, line 5 the next heading.
    NAV_LINE_HEAD=(0 0 0 0 0 5 5 5 5 5)
    NAV_SCROLL_TOP=0
    _scroll_window 10 4 7
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "5 -1" ]
    # Drawn again it stays, and up goes back into the first group.
    _scroll_window 10 4 7
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "5 -1" ]
    _scroll_window 10 4 4
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "3 0" ]
}

@test "scroll: with one row it is the cursor's" {
    NAV_LINE_HEAD=(0 0 0)
    NAV_SCROLL_TOP=0
    _scroll_window 3 1 2
    [ "$NAV_SCROLL_TOP $NAV_SCROLL_PIN" = "2 -1" ]
}

@test "heading: a backslash in a name is text, not an escape" {
    TOWER_GROUP_NAME=([g_1]='a\nb')
    _group_heading g_1 20 "" 1
    [ "$(printf '%b' "$NAV_GROUP_ROW" | wc -l)" -eq 0 ]
    [[ "$(printf '%b' "$NAV_GROUP_ROW")" == *'a\nb'* ]]
}

@test "heading: the conductor's name without its title, then the notices, cut in that order" {
    TOWER_GROUP_NAME=([g_1]="G")
    group_unsent_set() { GROUP_UNSENT=2; }
    _group_heading g_1 1 "○ the lead — what it was told first" 1
    _strip_ansi_into "$NAV_GROUP_ROW"
    [ "$NAV_STRIPPED" = "G  ⚑ ○ the lead [2 notices]" ]
    NAV_GROUP_W=24
    _group_heading g_1 1 "○ the lead of a long name — title" 1
    _strip_ansi_into "$NAV_GROUP_ROW"
    [[ "$NAV_STRIPPED" == "G  ⚑ ○ the lead"*"… [2]" ]]
    # The words of a start in progress stay.
    _group_heading g_1 1 "○ ${NAV_C_DIM}x — starting…${NAV_C_NORMAL}" 1
    [[ "$NAV_GROUP_ROW" == *"starting…"* ]]
}

@test "the key list with v fits in 80 cells, as the one without groups" {
    [ "$(str_display_width "$NAV_GROUP_KEYS")" -le 80 ]
}

@test "a row cut once is not cut again" {
    local calls=0
    eval "_real$(declare -f _jump_fit)"
    _jump_fit() {
        calls=$((calls + 1))
        _real_jump_fit "$@"
    }
    local long="○ $(printf 'とても長い題名%.0s' {1..12})"
    _group_session_row "    " "$long"
    first="$NAV_GROUP_ROW"
    _group_session_row "    " "$long"
    [ "$calls" -eq 1 ]
    [ "$NAV_GROUP_ROW" = "$first" ]
}
