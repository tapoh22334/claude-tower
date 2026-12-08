#!/usr/bin/env bats
# Filter tabs over the Navigator list (#213): All / Ask / Reply / Done.
# The arrays keep every row; only drawing and movement read the tab.

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

setup() {
    source_common
    setup_test_env
}

teardown() {
    teardown_test_env
}

# Two projects and an unrecoverable row:
#   0 dir:/p/alpha  1 tower_a1 (ask)  2 tower_a2 (reply)
#   3 dir:/p/beta   4 tower_b1 (reply) 5 tower_b2 (-)
#   6 tower_dead (done, broken)
_fixture() {
    signal_view_update_async() { :; }
    signal_view_moved() { :; }
    _flush_pending_view_signal() { :; }
    TOWER_TERM_LINES=30
    TOWER_TERM_COLS=80
    tput() { return 1; }
    SESSION_IDS=("dir:/p/alpha" "tower_a1" "tower_a2" "dir:/p/beta" "tower_b1" "tower_b2" "tower_dead")
    SESSION_DISPLAYS=("alpha ──" "a one" "a two" "beta ──" "b one" "b two" "✗ dead one")
    SESSION_DIRS=("/p/alpha" "/p/alpha" "/p/alpha" "/p/beta" "/p/beta" "/p/beta" "")
    SESSION_HEADERS=("" "" "" "" "" "" "")
    BROKEN_START=6
    SESSION_TAB=([tower_a1]=ask [tower_a2]=reply [tower_b1]=reply [tower_dead]="done")
    NAV_SEARCH_QUERY=""
    NAV_SEARCH_MSG=""
    nav_tab_reset
    NAV_TABS_READY=1
    set_nav_selected "tower_a2"
}

_visible() {
    local i out=""
    for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
        ((NAV_VISIBLE[i])) && out+="$i,"
    done
    printf '%s' "$out"
}

_go_tab() {
    NAV_TAB_INDEX=$1
    NAV_TAB_PARKED=0
}

# ----------------------------------------------------------------------------
# Which tab a session is in
# ----------------------------------------------------------------------------

@test "row tab: broken is done, dormant is in no tab, a done mark wins over waiting" {
    source "$NAV"
    session_done_current() { [[ "$1" == tower_fin ]]; }
    session_attention() { ATTENTION=needs_reply; }
    nav_row_tab_for tower_x dead
    [ "$NAV_ROW_TAB" = "done" ]
    nav_row_tab_for tower_x lost
    [ "$NAV_ROW_TAB" = "done" ]
    nav_row_tab_for tower_x dormant
    [ -z "$NAV_ROW_TAB" ]
    nav_row_tab_for tower_fin active
    [ "$NAV_ROW_TAB" = "done" ]
}

@test "row tab: needs_approval is Ask, needs_reply is Reply, working and background are in none" {
    source "$NAV"
    session_done_current() { return 1; }
    local a
    for a in needs_approval:ask needs_reply:reply working: background:; do
        eval "session_attention() { ATTENTION=${a%%:*}; }"
        nav_row_tab_for tower_x active
        [ "$NAV_ROW_TAB" = "${a#*:}" ]
    done
}

# ----------------------------------------------------------------------------
# Cache
# ----------------------------------------------------------------------------

@test "cache: the tabs survive the round-trip, and a cache without them loads with none" {
    source "$NAV"
    _fixture
    _serialize_session_state >"$(_session_cache_file)"
    SESSION_TAB=()
    _load_session_state
    [ "${SESSION_TAB[tower_a1]}" = ask ]
    [ "${SESSION_TAB[tower_b1]}" = reply ]
    [ "${SESSION_TAB[tower_dead]}" = "done" ]
    [ -z "${SESSION_TAB[tower_b2]:-}" ]
    # an older cache (no TAB lines) leaves no stale tabs behind
    grep -v '^TAB ' "$(_session_cache_file)" >"$BATS_TEST_TMPDIR/c"
    mv "$BATS_TEST_TMPDIR/c" "$(_session_cache_file)"
    _load_session_state
    [ "${#SESSION_TAB[@]}" -eq 0 ]
    [ "${#SESSION_IDS[@]}" -eq 7 ]
}

# ----------------------------------------------------------------------------
# Visibility and counts
# ----------------------------------------------------------------------------

@test "visibility: All shows every row; a filtered tab shows its sessions and their projects only" {
    source "$NAV"
    _fixture
    _nav_tab_visibility -1
    [ "$(_visible)" = "0,1,2,3,4,5,6," ]
    _go_tab 1
    _nav_tab_visibility -1
    [ "$(_visible)" = "0,1," ]
    _go_tab 2
    _nav_tab_visibility -1
    [ "$(_visible)" = "0,2,3,4," ]
    _go_tab 3
    _nav_tab_visibility -1
    [ "$(_visible)" = "6," ]
}

@test "visibility: counts are per tab, sessions only" {
    source "$NAV"
    _fixture
    _nav_tab_visibility -1
    [ "${NAV_TAB_COUNT[all]}" -eq 5 ]
    [ "${NAV_TAB_COUNT[ask]}" -eq 1 ]
    [ "${NAV_TAB_COUNT[reply]}" -eq 2 ]
    [ "${NAV_TAB_COUNT[done]}" -eq 1 ]
}

@test "visibility: the cursor's row stays shown after it stops matching" {
    source "$NAV"
    _fixture
    _go_tab 1
    # tower_a1 was answered: the rebuild moved it to Reply
    SESSION_TAB[tower_a1]=reply
    _nav_tab_visibility 1
    [ "$(_visible)" = "0,1," ]
    _nav_tab_visibility -1
    [ "$(_visible)" = "" ]
}

# ----------------------------------------------------------------------------
# Movement
# ----------------------------------------------------------------------------

@test "move: j/k step over hidden rows and wrap within the tab" {
    source "$NAV"
    _fixture
    _go_tab 2
    move_selection down 2 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 3 ]
    move_selection down 4 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 0 ]
    move_selection up 0 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 4 ]
    [ "$(get_nav_selected)" = "tower_b1" ]
}

@test "move: on All, j/k are unchanged (every row, wrapping)" {
    source "$NAV"
    _fixture
    move_selection down 6 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 0 ]
    move_selection up 0 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 6 ]
}

@test "move: g / G go to the tab's first / last session" {
    source "$NAV"
    _fixture
    _go_tab 2
    go_first 4 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 2 ]
    go_last 2 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 4 ]
}

# ----------------------------------------------------------------------------
# Switching tabs
# ----------------------------------------------------------------------------

@test "cycle: Tab goes All → Ask → Reply → Done → All, Shift-Tab back" {
    source "$NAV"
    _fixture
    nav_tab_cycle next 2
    [ "$(nav_tab)" = ask ]
    nav_tab_cycle next "$NAV_NEW_INDEX"
    [ "$(nav_tab)" = reply ]
    nav_tab_cycle next "$NAV_NEW_INDEX"
    [ "$(nav_tab)" = "done" ]
    nav_tab_cycle next "$NAV_NEW_INDEX"
    [ "$(nav_tab)" = all ]
    nav_tab_cycle prev "$NAV_NEW_INDEX"
    [ "$(nav_tab)" = "done" ]
}

@test "cycle: the cursor moves to the tab's first session unless its row matches" {
    source "$NAV"
    _fixture
    nav_tab_cycle next 2
    [ "$NAV_NEW_INDEX" -eq 1 ]
    [ "$(get_nav_selected)" = "tower_a1" ]
    nav_tab_cycle next 1
    [ "$NAV_NEW_INDEX" -eq 2 ]
    # already on a Reply row: stays when Reply is chosen again from All
    nav_tab_reset
    NAV_TAB_INDEX=1
    nav_tab_cycle next 4
    [ "$NAV_NEW_INDEX" -eq 4 ]
}

@test "cycle: a tab with nothing in it parks; row keys are off until a row arrives" {
    source "$NAV"
    _fixture
    SESSION_TAB=([tower_a2]=reply)
    nav_tab_cycle next 2
    [ "$(nav_tab)" = ask ]
    [ "$NAV_TAB_PARKED" -eq 1 ]
    [ "$NAV_NEW_INDEX" -eq 2 ]
    nav_tab_empty 2
    # nothing arrived yet
    run nav_tab_unpark
    [ "$status" -eq 1 ]
    SESSION_TAB[tower_b1]=ask
    nav_tab_unpark
    [ "$NAV_NEW_INDEX" -eq 4 ]
    [ "$(get_nav_selected)" = "tower_b1" ]
    [ "$NAV_TAB_PARKED" -eq 0 ]
    run nav_tab_empty 4
    [ "$status" -eq 1 ]
}

# ----------------------------------------------------------------------------
# Drawing
# ----------------------------------------------------------------------------

@test "render: a filtered tab draws only its rows, with the tab bar and counts" {
    source "$NAV"
    _fixture
    _go_tab 1
    local out
    out=$(render_list 1 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"All 5"*"Ask 1"*"Reply 2"*"Done 1"* ]]
    [[ "$out" == *"a one"* ]]
    [[ "$out" != *"a two"* ]]
    [[ "$out" != *"beta"* ]]
    [[ "$out" != *"unrecoverable"* ]]
}

@test "render: the unrecoverable rule comes with the broken rows on Done" {
    source "$NAV"
    _fixture
    _go_tab 3
    local out
    out=$(render_list 6 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"unrecoverable"*"dead one"* ]]
    [[ "$out" != *"alpha"* ]]
}

@test "render: an empty tab says so instead of drawing nothing" {
    source "$NAV"
    _fixture
    SESSION_TAB=()
    _go_tab 1
    NAV_TAB_PARKED=1
    local out
    out=$(render_list 2 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"nothing here"* ]]
    [[ "$out" != *"a two"* ]]
}

@test "render: the tab bar drops tabs rather than wrap in a narrow pane" {
    source "$NAV"
    _fixture
    _nav_tab_visibility -1
    _nav_tab_bar 20
    local plain
    plain=$(sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' <<<"$NAV_TAB_BAR")
    [ "${#plain}" -le 20 ]
    [[ "$plain" == *"All 5"* ]]
}

# ----------------------------------------------------------------------------
# Keys
# ----------------------------------------------------------------------------

@test "keys: Tab and Shift-Tab switch tabs; t opens Tile; Queue and Tail are gone" {
    source "$NAV"
    declare -f main_loop | grep -q 'nav_tab_cycle next'
    declare -f main_loop | grep -q "'\[Z')"
    declare -f main_loop | grep -q 'switch_to_tile'
    if declare -f switch_to_queue >/dev/null || declare -f switch_to_tail >/dev/null; then
        return 1
    fi
    [ ! -e "$PROJECT_ROOT/tmux-plugin/scripts/queue-view.sh" ]
    [ ! -e "$PROJECT_ROOT/tmux-plugin/scripts/tail-view.sh" ]
}

@test "visibility: a project row under the cursor stays shown after its last match leaves" {
    source "$NAV"
    _fixture
    _go_tab 2
    # j from a two lands on the beta header; then b1 stops waiting
    move_selection down 2 >/dev/null
    [ "$NAV_NEW_INDEX" -eq 3 ]
    unset 'SESSION_TAB[tower_b1]'
    _nav_tab_visibility 3
    [ "$(_visible)" = "0,2,3," ]
    run nav_tab_empty 3
    [ "$status" -eq 1 ]
}

@test "keys: on a parked tab, : goes back to All before taking the cursor's row" {
    source "$NAV"
    declare -f main_loop | grep -A2 '"\$key" == ":" ]] && ((NAV_TAB_PARKED))' | grep -q nav_tab_reset
}

# ----------------------------------------------------------------------------
# Before the tabs are worked out (#218)
# ----------------------------------------------------------------------------

@test "loading: until the tabs are worked out the bar shows … for Ask/Reply/Done, not 0" {
    source "$NAV"
    _fixture
    SESSION_TAB=()
    NAV_TABS_READY=0
    _nav_tab_visibility -1
    _nav_tab_bar 80
    local plain
    plain=$(sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' <<<"$NAV_TAB_BAR")
    [[ "$plain" == *"All 5"*"Ask …"*"Reply …"*"Done …"* ]]
    [[ "$plain" != *"Ask 0"* ]]
}

@test "loading: an empty tab says it is loading, then the first match takes the cursor" {
    source "$NAV"
    _fixture
    SESSION_TAB=()
    NAV_TABS_READY=0
    nav_tab_cycle next 2
    local out
    out=$(render_list 2 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"loading"* ]]
    [[ "$out" != *"nothing here"* ]]
    # the rebuild lands
    SESSION_TAB=([tower_b1]=ask)
    NAV_TABS_READY=1
    nav_tab_unpark
    [ "$NAV_NEW_INDEX" -eq 4 ]
    out=$(render_list 4 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"Ask 1"* ]]
}

@test "loading: after the tabs are worked out an empty tab is 0 and says nothing is there" {
    source "$NAV"
    _fixture
    SESSION_TAB=()
    nav_tab_cycle next 2
    local out
    out=$(render_list 2 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    [[ "$out" == *"Ask 0"* ]]
    [[ "$out" == *"nothing here"* ]]
}

@test "loading: the cache carries whether the tabs were worked out; an older cache goes by its TAB lines" {
    source "$NAV"
    _fixture
    _serialize_session_state >"$(_session_cache_file)"
    NAV_TABS_READY=0
    _load_session_state
    [ "$NAV_TABS_READY" -eq 1 ]
    NAV_TABS_READY=0
    _serialize_session_state >"$(_session_cache_file)"
    NAV_TABS_READY=1
    _load_session_state
    [ "$NAV_TABS_READY" -eq 0 ]
    # an older loop's cache: TAB lines, no TABS_READY line -> worked out
    NAV_TABS_READY=1
    _serialize_session_state | grep -v '^TABS_READY ' >"$(_session_cache_file)"
    NAV_TABS_READY=0
    _load_session_state
    [ "$NAV_TABS_READY" -eq 1 ]
    # neither -> not yet
    _serialize_session_state | grep -v '^TABS_READY \|^TAB ' >"$(_session_cache_file)"
    NAV_TABS_READY=1
    _load_session_state
    [ "$NAV_TABS_READY" -eq 0 ]
}

@test "loading: a build without tabs marks them not ready; a full build marks them ready" {
    source "$NAV"
    _fixture
    list_all_sessions() { :; }
    list_projects() { :; }
    build_live_id_map() { :; }
    build_session_list notabs
    [ "$NAV_TABS_READY" -eq 0 ]
    build_session_list
    [ "$NAV_TABS_READY" -eq 1 ]
}
