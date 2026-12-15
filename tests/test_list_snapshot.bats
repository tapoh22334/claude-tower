#!/usr/bin/env bats
# lib/list-snapshot.sh (#97, #170): one tmux read per list build, the
# per-build memo, fork-free capture, and the short-lived list --json cache.
# Each helper must give the answer the code it replaced gave.

bats_require_minimum_version 1.5.0
load 'test_helper'

A="aaaaaaaa-0000-4000-8000-000000000001"
B="bbbbbbbb-0000-4000-8000-000000000002"
C="cccccccc-0000-4000-8000-000000000003"

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/history.jsonl"
    : >"$CLAUDE_HISTORY_FILE"
    TOWER="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
    WORK="$CLAUDE_TOWER_TEST_ROOT/work"
    mkdir -p "$WORK"
}

teardown() {
    tower_snapshot_drop 2>/dev/null || true
    teardown_test_env
}

_live() {
    create_mock_metadata "tower_$1"
    create_mock_jsonl s "$1" "$WORK" >/dev/null
    session_tmux new-session -d -s "tower_$1" -x 80 -y 20 -c "$WORK" "printf '%s\\n' 'pane of $1'; cat"
    screen_once_shown "tower_$1" "pane of $1"
}

# --- snapshot ---------------------------------------------------------------

@test "snapshot: every live session and the text of its Claude pane" {
    _live "$A"
    _live "$B"
    tower_snapshot_take
    [ -n "$TOWER_SNAP_READY" ]
    tower_session_live "tower_$A"
    tower_session_live "tower_$B"
    ! tower_session_live "tower_$C"
    tower_snapshot_pane "tower_$A"
    [[ "$TOWER_PANE_TEXT" == *"pane of $A"* ]]
    tower_snapshot_pane "tower_$B"
    [[ "$TOWER_PANE_TEXT" == *"pane of $B"* ]]
}

@test "snapshot: the same text a capture-pane of the session gives, blank lines aside" {
    _live "$A"
    local direct
    direct=$(session_tmux capture-pane -t "tower_$A:^" -p)
    tower_nonblank_lines "$direct"
    tower_snapshot_take
    tower_snapshot_pane "tower_$A"
    [ "$TOWER_PANE_TEXT" = "$TOWER_NONBLANK" ]
}

@test "snapshot: sessions go to tmux in batches, and all of them are read" {
    _live "$A"
    _live "$B"
    _live "$C"
    TOWER_SNAP_BATCH=1
    tower_snapshot_take
    [ "${#TOWER_SNAP_PANE[@]}" -eq 3 ]
    tower_snapshot_pane "tower_$C"
    [[ "$TOWER_PANE_TEXT" == *"pane of $C"* ]]
}

@test "snapshot: a session that ends mid-chain is skipped, the rest still read" {
    _live "$A"
    _live "$C"
    # list-sessions names a session that is gone by the time it is captured.
    session_tmux() {
        if [[ "$1" == list-sessions ]]; then
            printf '%s\n' "tower_$A" "tower_$B" "tower_$C"
            return 0
        fi
        TMUX= tmux -L "$TOWER_SESSION_SOCKET" "$@"
    }
    tower_snapshot_take
    tower_snapshot_pane "tower_$A"
    ! tower_snapshot_pane "tower_$B"
    tower_snapshot_pane "tower_$C"
    [[ "$TOWER_PANE_TEXT" == *"pane of $C"* ]]
}

@test "snapshot: dropped, every reader asks tmux itself again" {
    _live "$A"
    tower_snapshot_take
    tower_snapshot_drop
    [ -z "$TOWER_SNAP_READY" ]
    ! tower_snapshot_pane "tower_$A"
    tower_session_live "tower_$A"
}

# --- fork-free capture --------------------------------------------------------

_out() { printf '%s' "$1"; return "${2:-0}"; }

@test "tower_capture: the value and status VAR=\$(...) gives, in a build and out of one" {
    local v rc
    for phase in out in; do
        [[ "$phase" == in ]] && tower_snapshot_take
        tower_capture v _out $'two\nlines\n\n\n' && rc=0 || rc=$?
        [ "$v" = $'two\nlines' ]
        [ "$rc" -eq 0 ]
        tower_capture v _out "x" 3 && rc=0 || rc=$?
        [ "$v" = x ]
        [ "$rc" -eq 3 ]
        tower_capture v _out "" && rc=0 || rc=$?
        [ -z "$v" ]
    done
}

_outer() { local inner; tower_capture inner _out "in"; printf 'out(%s)' "$inner"; }

@test "tower_capture: a capture inside a capture does not overwrite the outer one" {
    tower_snapshot_take
    local v
    tower_capture v _outer
    [ "$v" = "out(in)" ]
}

@test "tower_capture: the build's files go with the build" {
    tower_snapshot_take
    local dir="$TOWER_CAP_DIR" v
    [ -d "$dir" ]
    tower_capture v _out "x"
    tower_snapshot_drop
    [ ! -e "$dir" ]
}

# --- memo -------------------------------------------------------------------

@test "memo: a stubbed function still decides the answer" {
    find_session_jsonl() { echo "/stub/$1.jsonl"; }
    tower_snapshot_take
    _memo_jsonl "$A"
    [ "$MEMO_JSONL" = "/stub/$A.jsonl" ]
}

@test "memo: asked once per build, afresh outside one" {
    local calls="$BATS_TEST_TMPDIR/calls"
    find_session_jsonl() { echo x >>"$calls"; echo "/stub/$1.jsonl"; }
    tower_snapshot_take
    _memo_jsonl "$A"
    _memo_jsonl "$A"
    [ "$(wc -l <"$calls")" -eq 1 ]
    tower_snapshot_drop
    _memo_jsonl "$A"
    _memo_jsonl "$A"
    [ "$(wc -l <"$calls")" -eq 3 ]
}

@test "memo: a failure is remembered as a failure" {
    find_session_jsonl() { return 1; }
    tower_snapshot_take
    ! _memo_jsonl "$A"
    ! _memo_jsonl "$A"
}

@test "prefill: cwd and activity are those get_session_cwd and get_session_activity give" {
    local ja jb sub
    ja=$(create_mock_jsonl s "$A" "$WORK")
    jb=$(create_mock_jsonl s "$B" "")   # no cwd line
    sub="${ja%.jsonl}/subagents"
    mkdir -p "$sub"
    echo '{}' >"$sub/agent-1.jsonl"
    touch -d "2030-01-01 00:00:00" "$sub/agent-1.jsonl"
    touch -d "2020-01-01 00:00:00" "$jb"
    local want_cwd want_a want_b
    want_cwd=$(get_session_cwd "$ja")
    want_a=$(get_session_activity "$ja")
    want_b=$(get_session_activity "$jb")
    tower_snapshot_take
    _tower_transcript_prefill "$ja" "$jb"
    [ "${TOWER_MEMO["w:$ja"]}" = "0:$want_cwd" ]
    [ "${TOWER_MEMO["w:$jb"]}" = "1:" ]
    [ "${TOWER_MEMO["a:$ja"]}" = "0:$want_a" ]
    [ "${TOWER_MEMO["a:$jb"]}" = "0:$want_b" ]
    [ "$want_a" = "$(date -d '2030-01-01 00:00:00' +%s)" ]
}

@test "prefill: titles come from one pass over the history, as the grep found them" {
    local h="$CLAUDE_HISTORY_FILE" i
    for i in 1 2 3 4 5 6 7; do
        printf '{"display":"/clear","sessionId":"%s"}\n' "$A" >>"$h"
    done
    printf '{"display":"the real work here","sessionId":"%s"}\n' "$B" >>"$h"
    printf '{"display":"quoting \\"sessionId\\":\\"%s\\" in text","sessionId":"%s"}\n' "$B" "$C" >>"$h"
    local want_a want_b want_c
    want_a=$(get_session_title "$A") || want_a="<none>"
    want_b=$(get_session_title "$B") || want_b="<none>"
    want_c=$(get_session_title "$C") || want_c="<none>"
    tower_snapshot_take
    _tower_history_prefill "$A $B $C"
    [ -n "$TOWER_HIST_READY" ]
    local got
    got=$(get_session_title "$A") || got="<none>"
    [ "$got" = "$want_a" ]
    got=$(get_session_title "$B") || got="<none>"
    [ "$got" = "$want_b" ]
    got=$(get_session_title "$C") || got="<none>"
    [ "$got" = "$want_c" ]
}

# --- display width ----------------------------------------------------------

@test "display width: the counted width is the walked width" {
    local s
    for s in "" abc "日本語のタイトル" "é ü ñ" "✦3 ⚙2" "🎉 emoji" "漢字 and ascii — dash" "x…"; do
        _str_display_width_set "$s"
        [ "$STR_DISPLAY_W" = "$(LC_ALL=C _utf8_walk "$s" -1)" ]
    done
}

# --- wait classification ----------------------------------------------------

@test "classify_pane_wait: blank lines still count toward the last 8, as tail did" {
    local text=$'esc to interrupt\n\n\n\n\n\n\n\n\n> '
    run classify_pane_wait "$text"
    [ "$output" = input ]
    run classify_pane_wait $'one\nesc to interrupt\n> '
    [ "$output" = "" ]
}

@test "classify_pane_wait: leaves nocasematch as it found it" {
    shopt -u nocasematch
    classify_pane_wait "x" >/dev/null
    ! shopt -q nocasematch
    shopt -s nocasematch
    classify_pane_wait "x" >/dev/null
    shopt -q nocasematch
    shopt -u nocasematch
}

# --- list --json cache --------------------------------------------------------

@test "list --json cache: a second call within the TTL gets the first answer" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    local first="$output"
    # Gone from tmux, registry untouched: only a fresh build would notice.
    session_tmux kill-session -t "tower_$A"
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    [ "$output" = "$first" ]
    [ "$(jq -r '.[0].state' <<<"$output")" = active ]
}

@test "list --json cache: a change to the registry is seen at once" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    run --separate-stderr "$TOWER" list --json
    [ "$(jq length <<<"$output")" -eq 1 ]
    sleep 1   # mtimes in whole seconds on some file systems
    create_mock_metadata "tower_$B"
    run --separate-stderr "$TOWER" list --json
    [ "$(jq length <<<"$output")" -eq 2 ]
}

@test "list --json cache: the age counts from when the build finished" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=3
    run --separate-stderr "$TOWER" list --json
    local first="$output" f="$CLAUDE_TOWER_NAV_STATE_DIR/list-json.cache" head rest
    # A build that started 60 s ago and finished just now.
    head=$(head -1 "$f")
    rest=$(tail -n +2 "$f")
    printf '%s %s\n%s\n' "$((${head%% *} - 60))" "${head#* }" "$rest" >"$f"
    touch -d "@$((${head%% *} - 60))" "$f"
    touch -d "@$((${head%% *} - 120))" "$CLAUDE_TOWER_METADATA_DIR"
    session_tmux kill-session -t "tower_$A"
    run --separate-stderr "$TOWER" list --json
    [ "$output" = "$first" ]
}

@test "list --json cache: a registry change made while it was built is not hidden" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    run --separate-stderr "$TOWER" list --json
    local f="$CLAUDE_TOWER_NAV_STATE_DIR/list-json.cache" now
    now=$(date +%s)
    # The build began 10 s ago; the registry changed 5 s ago, mid-build.
    touch -d "@$((now - 10))" "$f"
    create_mock_metadata "tower_$B"
    touch -d "@$((now - 5))" "$CLAUDE_TOWER_METADATA_DIR"
    run --separate-stderr "$TOWER" list --json
    [ "$(jq length <<<"$output")" -eq 2 ]
}

@test "list --json cache: another socket's answer is not handed out" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    run --separate-stderr "$TOWER" list --json
    [ "$(jq length <<<"$output")" -eq 1 ]
    CLAUDE_TOWER_SESSION_SOCKET="$CLAUDE_TOWER_SESSION_SOCKET-other" \
        run --separate-stderr "$TOWER" list --json
    [ "$(jq -r '.[0].state' <<<"$output")" = dormant ]
}

@test "list --json cache: calls that build at the same time each get the whole array" {
    # Aquarium and the MCP server poll at once, so builds overlap. Each must
    # write its own temporary files: with one shared name, the first to
    # finish deleted the file the other was still writing, and that call
    # failed with exit 1 (restore_sessions in the MCP server, 2026-12-15).
    _live "$A"
    _live "$B"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    local i
    for i in 1 2 3 4; do
        "$TOWER" list --json >"$BATS_TEST_TMPDIR/out$i" 2>"$BATS_TEST_TMPDIR/err$i" &
    done
    wait
    for i in 1 2 3 4; do
        [ "$(jq length <"$BATS_TEST_TMPDIR/out$i")" -eq 2 ]
    done
    # Nothing left behind but the cache itself.
    [ -z "$(ls "$CLAUDE_TOWER_NAV_STATE_DIR" | grep 'list-json\.cache\.')" ]
}

@test "list --json cache: TTL 0 builds every time" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=0
    run --separate-stderr "$TOWER" list --json
    [ "$(jq -r '.[0].state' <<<"$output")" = active ]
    session_tmux kill-session -t "tower_$A"
    run --separate-stderr "$TOWER" list --json
    [ "$(jq -r '.[0].state' <<<"$output")" = dormant ]
    [ ! -e "$CLAUDE_TOWER_NAV_STATE_DIR/list-json.cache" ]
}

@test "list --json cache: --state, --done and --id are never served from it" {
    _live "$A"
    export CLAUDE_TOWER_LIST_JSON_TTL=30
    run --separate-stderr "$TOWER" list --json
    session_tmux kill-session -t "tower_$A"
    run --separate-stderr "$TOWER" list --json --state dormant
    [ "$(jq length <<<"$output")" -eq 1 ]
    run --separate-stderr "$TOWER" list --json --id "tower_$A"
    [ "$(jq -r '.[0].state' <<<"$output")" = dormant ]
}
