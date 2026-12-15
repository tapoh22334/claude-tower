#!/usr/bin/env bats
# Acceptance for 009-list-cpu-round2 (#226): the list build forks less, the
# Navigator's tick reuses its last frame when only the spinner moved, plain
# `tower list --json` is reused for 10 s, and the Navigator does not rebuild on
# its own while no terminal is attached. Test names equal the scenario names in
# value/009-list-cpu-round2/acceptance/009-list-cpu-round2.feature; the
# scenarios marked "# compare" there run in acceptance/compare.sh instead.

bats_require_minimum_version 1.5.0
load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
A="aaaaaaaa-0000-4000-8000-000000000001"

setup() {
    source_common
    setup_test_env
}

teardown() {
    tower_snapshot_drop 2>/dev/null || true
    teardown_test_env
}

_rows() {
    signal_view_update_async() { :; }
    _flush_pending_view_signal() { :; }
    TOWER_TERM_LINES=30
    TOWER_TERM_COLS=80
    tput() { return 1; }
    SESSION_IDS=("dir:/p/alpha" "tower_a1" "tower_a2")
    SESSION_DISPLAYS=("alpha ──" "$1 one" "two")
    SESSION_DIRS=("/p/alpha" "/p/alpha" "/p/alpha")
    SESSION_HEADERS=()
    BROKEN_START=-1
    NAV_SEARCH_QUERY=""
    NAV_SEARCH_MSG=""
    SPIN_TICK=0
}

@test "スピナーだけが変わる tick では、前の画面のスピナーだけを差し替えて出力する" {
    source "$NAV"
    _rows "$SPIN_PLACEHOLDER"
    render_list 1 >/dev/null
    SPIN_TICK=1
    local reused fresh
    NAV_SPIN_ONLY=1
    reused=$(render_list 1; printf x)
    NAV_SPIN_ONLY=0
    fresh=$(render_list 1; printf x)
    [ "$reused" = "$fresh" ]
    [[ "$fresh" == *"${SPINNER_FRAMES[1]}"* ]]
    [[ "$fresh" != *"${SPINNER_FRAMES[0]}"* ]]
}

@test "スピナーのない画面では、スピナーだけが変わる tick に何も出力しない" {
    source "$NAV"
    _rows "idle"
    render_list 1 >/dev/null
    SPIN_TICK=1
    NAV_SPIN_ONLY=1
    run render_list 1
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "選択や一覧や端末の大きさが変わったら、画面を組み立て直す" {
    source "$NAV"
    _rows "$SPIN_PLACEHOLDER"
    render_list 1 >/dev/null
    local got want
    # The selection moved.
    NAV_SPIN_ONLY=1
    got=$(render_list 2; printf x)
    want=$(render_list 2; printf x)
    [ "$got" = "$want" ]
    [[ "$got" == *"two"* ]]
    # A row changed.
    render_list 1 >/dev/null
    SESSION_DISPLAYS[2]="three"
    NAV_SPIN_ONLY=1
    got=$(render_list 1; printf x)
    [[ "$got" == *"three"* ]]
    # The size was marked stale.
    render_list 1 >/dev/null
    TOWER_TERM_COLS=60
    _nav_term_size_stale
    NAV_SPIN_ONLY=1
    got=$(render_list 1; printf x)
    NAV_SPIN_ONLY=0
    want=$(render_list 1; printf x)
    [ "$got" = "$want" ]
    # The flag is a one-shot: the next frame is drawn in full unless the loop
    # sets it again.
    [ "${NAV_SPIN_ONLY:-0}" -eq 0 ]
}

@test "focus が変わったら、描画の途中で変わった場合も、次の tick で画面を組み立て直す" {
    source "$NAV"
    _rows "$SPIN_PLACEHOLDER"
    echo list >"$TOWER_NAV_FOCUS_FILE"
    render_list 1 >/dev/null
    local got
    # Between frames: the view took focus.
    echo view >"$TOWER_NAV_FOCUS_FILE"
    NAV_SPIN_ONLY=1
    got=$(render_list 1; printf x)
    [[ "$got" == *"[─────]"* ]]
    # $(...) ran the tick in a subshell, so the one-shot flag is still set here.
    NAV_SPIN_ONLY=0
    # During a frame: drawn from the focus read at its start ("list"), while
    # the view takes focus mid-frame. The next spinner-only tick must not
    # keep that [ACTIVE] frame.
    echo list >"$TOWER_NAV_FOCUS_FILE"
    eval "_orig_tab_bar() $(declare -f _nav_tab_bar | tail -n +2)"
    _nav_tab_bar() { echo view >"$TOWER_NAV_FOCUS_FILE"; _orig_tab_bar "$@"; }
    got=$(render_list 1; printf x)
    [[ "$got" == *"[ACTIVE]"* ]]
    echo list >"$TOWER_NAV_FOCUS_FILE"
    render_list 1 >/dev/null
    _nav_tab_bar() { _orig_tab_bar "$@"; }
    NAV_SPIN_ONLY=1
    got=$(render_list 1; printf x)
    [[ "$got" == *"[─────]"* ]]
}

@test "一覧の再構築のグループの段でも、その回の snapshot と一時ディレクトリを使う" {
    source "$NAV"
    local work="$CLAUDE_TOWER_TEST_ROOT/work"
    mkdir -p "$work"
    create_mock_metadata "tower_$A"
    create_mock_jsonl s "$A" "$work" >/dev/null
    session_tmux new-session -d -s "tower_$A" -x 80 -y 20 -c "$work" "printf '%s\\n' 'pane of $A'; cat"
    screen_once_shown "tower_$A" "pane of $A"
    local rec="$BATS_TEST_TMPDIR/header"
    eval "_orig_header() $(declare -f _compose_group_header | tail -n +2)"
    _compose_group_header() {
        printf '%s|%s\n' "${TOWER_CAP_DIR:-none}" "${TOWER_SNAP_READY:-none}" >>"$rec"
        _orig_header "$@"
    }
    export TOWER_TERM_COLS=60 TOWER_TERM_LINES=30
    build_session_list notabs
    [ -s "$rec" ]
    run grep -c 'none' "$rec"
    [ "$output" = 0 ]
    # Dropped once the build is done.
    [ -z "$TOWER_CAP_DIR" ]
    [ -z "$TOWER_SNAP_READY" ]
}

@test "pane と Claude のプロセスの対応は、tty ごとに検索して求め、結果は変わらない" {
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR"
    local s1=11111111-1111-4111-8111-111111111111 s2=22222222-2222-4222-8222-222222222222
    local s3=33333333-3333-4333-8333-333333333333 s4=44444444-4444-4444-8444-444444444444
    local p
    for p in 501:$s1 502:$s2 503:$s3 504:$s4; do
        printf '{"pid":%s,"sessionId":"%s","cwd":"/p","kind":"interactive"}\n' "${p%%:*}" "${p#*:}" >"$CLAUDE_LIVE_SESSIONS_DIR/${p%%:*}.json"
    done
    list_live_claude_processes() {
        printf '%s\t501\t/p\n%s\t502\t/p\n%s\t503\t/p\n%s\t504\t/p\n' "$s1" "$s2" "$s3" "$s4"
    }
    # 503 and 504 share pts/9: the first one ps lists wins, as before.
    ps() { printf ' 501 pts/7\n 502 pts/8\n 503 pts/9\n 504 pts/9\n 505 ?\n'; }
    session_tmux() {
        case "$1" in
            list-panes) printf 'tower_one\t/dev/pts/8\ntower_two\t/dev/pts/7\ntower_three\t/dev/pts/9\ntower_four\t/dev/pts/3\n' ;;
            *) return 1 ;;
        esac
    }
    record_live_id() { :; }
    build_live_id_map
    [ "$LIVE_ID_MAP" = "tower_one	$s2
tower_two	$s1
tower_three	$s3
" ]
}

@test "条件を付けない tower list --json は、既定で 10 秒間、同じ結果を返す" {
    local work="$CLAUDE_TOWER_TEST_ROOT/work" tower="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
    mkdir -p "$work"
    create_mock_metadata "tower_$A"
    create_mock_jsonl s "$A" "$work" >/dev/null
    session_tmux new-session -d -s "tower_$A" -x 80 -y 20 -c "$work" "printf '%s\\n' 'pane of $A'; cat"
    screen_once_shown "tower_$A" "pane of $A"
    unset CLAUDE_TOWER_LIST_JSON_TTL
    run --separate-stderr "$tower" list --json
    [ "$status" -eq 0 ]
    local first="$output"
    session_tmux kill-session -t "tower_$A"
    run --separate-stderr "$tower" list --json
    [ "$status" -eq 0 ]
    [ "$output" = "$first" ]
    run grep -c 'LIST_JSON_TTL="${CLAUDE_TOWER_LIST_JSON_TTL:-10}"' "$PROJECT_ROOT/tmux-plugin/scripts/session-list.sh"
    [ "$output" = 1 ]
}

_rebuild_fixture() {
    source "$NAV"
    build_session_list() { echo built >>"$BATS_TEST_TMPDIR/builds"; }
    _publish_rebuild() { :; }
    _REBUILD_PID=""
    _REBUILD_DONE_AT=0
    _REBUILD_WANTED=0
}

_wait_builds() {
    local n="$1" i
    for ((i = 0; i < 50; i++)); do
        [[ -f "$BATS_TEST_TMPDIR/builds" && $(grep -c . "$BATS_TEST_TMPDIR/builds") -ge $n ]] && return 0
        sleep 0.1
    done
    return 1
}

@test "Navigator に接続している端末がない間は、自動の再構築を 60 秒に 1 回にする" {
    _rebuild_fixture
    _nav_has_client() { return 1; }
    local t=1000
    _now_seconds() { echo "$t"; }
    # The last rebuild ended 20 s ago: due with a terminal, not without one.
    _REBUILD_DONE_AT=980
    _spawn_background_rebuild
    [ -z "$_REBUILD_PID" ]
    # 61 s after it: due even with nobody looking.
    t=1041
    _spawn_background_rebuild
    [ -n "$_REBUILD_PID" ]
    _wait_builds 1
}

@test "端末の有無は Navigator のサーバーに尋ね、尋ねられなければ端末があるものとする" {
    source "$NAV"
    unset CLAUDE_TOWER_NAV_IDLE_REBUILD
    nav_tmux() { [[ "$1" == list-clients ]] || return 1; printf '%s' "${FAKE_CLIENTS:-}"; }
    FAKE_CLIENTS=""
    ! _nav_has_client || false
    FAKE_CLIENTS="x"
    _nav_has_client
    nav_tmux() { return 1; }
    _nav_has_client
    CLAUDE_TOWER_NAV_IDLE_REBUILD=1
    nav_tmux() { printf ''; }
    _nav_has_client
}

@test "端末が接続していなくても、操作による再構築はすぐに始まる" {
    _rebuild_fixture
    _nav_has_client() { return 1; }
    _spawn_background_rebuild force
    [ -n "$_REBUILD_PID" ]
    _wait_builds 1
}

@test "端末が接続したら、次の refresh の tick で自動の再構築が始まる" {
    _rebuild_fixture
    local t=1000
    _now_seconds() { echo "$t"; }
    _REBUILD_DONE_AT=998
    _nav_has_client() { return 1; }
    _spawn_background_rebuild
    [ -z "$_REBUILD_PID" ]
    # Attached 2 s after the last rebuild: inside the usual 10 s gap, but
    # what is on screen may be from before the terminal went away.
    t=1002
    _nav_has_client() { return 0; }
    _spawn_background_rebuild
    [ -n "$_REBUILD_PID" ]
    _wait_builds 1
}
