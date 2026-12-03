#!/usr/bin/env bats
# A Tower row is keyed by the id the session was launched with. Claude can
# switch session inside the pane (/clear starts a new id), after which the
# row kept showing the old transcript's title and state, and the very same
# process was counted as an unmanaged ⚡ claude in the group header (#43).
# The pane's tty is the link: the claude whose tty is the pane's tty is the
# session the row is really showing. The map is built once per list build
# and persisted to the metadata, so the row keeps following that session
# after the pane is gone.

load 'test_helper'

setup() {
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    source_common
    setup_test_env
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR"
    # pid 501 runs live-1 on pts/7 (the pane of tower_reg-0000); pid 502
    # runs stray-2 on pts/9, a plain terminal.
    printf '{"pid":501,"sessionId":"11111111-1111-4111-8111-111111111111","cwd":"/p/one","kind":"interactive"}\n' >"$CLAUDE_LIVE_SESSIONS_DIR/501.json"
    printf '{"pid":502,"sessionId":"22222222-2222-4222-8222-222222222222","cwd":"/p/one","kind":"interactive"}\n' >"$CLAUDE_LIVE_SESSIONS_DIR/502.json"
    list_live_claude_processes() {
        printf '11111111-1111-4111-8111-111111111111\t501\t/p/one\n22222222-2222-4222-8222-222222222222\t502\t/p/one\n'
    }
    ps() {
        echo "ps $*" >>"$BATS_TEST_TMPDIR/ps.calls"
        case "$*" in
            *"-p 501,502"*) printf ' 501 pts/7\n 502 pts/9\n' ;;
            *501*) echo "pts/7" ;;
            *502*) echo "pts/9" ;;
            *) echo "?" ;;
        esac
    }
    session_tmux() {
        case "$1" in
            list-panes) printf 'tower_reg-0000\t/dev/pts/7\n' ;;
            has-session) return 0 ;;
            *) return 1 ;;
        esac
    }
    save_metadata tower_reg-0000 "" /p/one
}

teardown() {
    teardown_test_env
}

LIVE1="11111111-1111-4111-8111-111111111111"

@test "live id: the claude on the pane's tty names the session the row really shows" {
    build_live_id_map
    run live_claude_id tower_reg-0000
    [ "$output" = "$LIVE1" ]
}

@test "live id: the map is built once and read from subshells — one ps per build, not per lookup" {
    build_live_id_map
    a=$(live_claude_id tower_reg-0000)
    b=$(live_claude_id tower_reg-0000)
    c=$(live_claude_id tower_reg-0000)
    [ "$a" = "$LIVE1" ] && [ "$b" = "$LIVE1" ] && [ "$c" = "$LIVE1" ]
    [ "$(grep -c 'ps -o pid=,tty=' "$BATS_TEST_TMPDIR/ps.calls")" -eq 1 ]
}

@test "live id: with no claude on the pane's tty, the registered id stands" {
    session_tmux() { case "$1" in list-panes) printf 'tower_reg-0000\t/dev/pts/42\n' ;; *) return 0 ;; esac; }
    build_live_id_map
    run live_claude_id tower_reg-0000
    [ "$output" = "reg-0000" ]
}

@test "live id: the switch is written to the metadata so it survives the pane" {
    build_live_id_map
    load_metadata tower_reg-0000
    [ "$META_LIVE_ID" = "$LIVE1" ]
    # Pane gone, map empty: the recorded id still drives the row.
    LIVE_ID_MAP=""
    run live_claude_id tower_reg-0000
    [ "$output" = "$LIVE1" ]
}

@test "live id: recording keeps created_at (a re-save would make the row look 'starting' again)" {
    local before
    before=$(grep '^created_at=' "$CLAUDE_TOWER_METADATA_DIR/tower_reg-0000.meta")
    build_live_id_map
    [ "$(grep '^created_at=' "$CLAUDE_TOWER_METADATA_DIR/tower_reg-0000.meta")" = "$before" ]
}

@test "unmanaged count: a claude running inside a Tower pane is not a stray" {
    build_live_id_map
    has_metadata() { return 1; }
    run count_unregistered_processes_in_dir /p/one
    # stray-2 on pts/9 counts; live-1 on the Tower pane pts/7 does not.
    [ "$output" = "1" ]
}

@test "display state: the transcript looked up is the live session's, not the launch id's" {
    build_live_id_map
    _session_is_fresh() { return 1; }
    find_session_jsonl() { echo "$1" >>"$BATS_TEST_TMPDIR/lookups"; return 1; }
    run get_display_state tower_reg-0000
    run cat "$BATS_TEST_TMPDIR/lookups"
    [[ "$output" == *"$LIVE1"* ]]
    [[ "$output" != *"reg-0000"* ]]
}

@test "unread: the seen mark compares against the live session's transcript" {
    build_live_id_map
    find_session_jsonl() { echo "$1" >>"$BATS_TEST_TMPDIR/lookups"; return 1; }
    mark_session_seen tower_reg-0000 || true
    run cat "$BATS_TEST_TMPDIR/lookups"
    [[ "$output" == *"$LIVE1"* ]]
    [[ "$output" != *"reg-0000"* ]]
}

@test "unread: after /clear, new output is checked on the transcript the mark was taken from" {
    # The mark is taken from the live (post-/clear) transcript. Checking the
    # launch id's transcript instead compared it with one that no longer
    # moves, so the session never read as unread again (#87).
    build_live_id_map
    TOWER_SEEN_DIR="$BATS_TEST_TMPDIR/seen"
    local old new
    old=$(create_mock_jsonl "-p-one" "reg-0000" "/p/one")
    new=$(create_mock_jsonl "-p-one" "$LIVE1" "/p/one")
    touch -d "2020-01-01 00:00:00" "$old"
    touch -d "2020-01-02 00:00:00" "$new"
    mark_session_seen tower_reg-0000
    touch -d "2020-01-03 00:00:00" "$new"
    run is_session_unread tower_reg-0000
    [ "$status" -eq 0 ]
}

@test "resume: r restarts the session the user was last in, not the launch id" {
    build_live_id_map
    # The session is dormant by the time r restarts it: its claude has exited.
    list_live_claude_processes() { :; }
    session_tmux() { case "$1" in has-session) return 1 ;; new-session) return 0 ;; *) echo "tmux $*" ;; esac; }
    _wait_for_shell_ready() { :; }
    _resolve_tower_program() { echo /usr/bin/claude; }
    handle_success() { :; }
    run start_claude_session tower_reg-0000 "$BATS_TEST_TMPDIR" resume
    [[ "$output" == *"--resume $LIVE1"* ]]
}

@test "live id: is_claude_process_alive reads the build's process table, not a rescan" {
    # A rescan walks ~/.claude/sessions with a ps per entry (~0.5s here);
    # the queue and the list ask once per paneless row (#86).
    build_live_id_map
    list_live_claude_processes() { echo x >>"$BATS_TEST_TMPDIR/rescan.calls"; }
    is_claude_process_alive "$LIVE1"
    ! is_claude_process_alive "33333333-3333-4333-8333-333333333333"
    [ ! -e "$BATS_TEST_TMPDIR/rescan.calls" ]
}

@test "live id: the process table is kept even when no pane exists" {
    session_tmux() { case "$1" in list-panes) return 0 ;; *) return 1 ;; esac; }
    build_live_id_map
    list_live_claude_processes() { echo x >>"$BATS_TEST_TMPDIR/rescan.calls"; }
    is_claude_process_alive "$LIVE1"
    [ ! -e "$BATS_TEST_TMPDIR/rescan.calls" ]
}

# After /clear the live id has no transcript until the first prompt (or an
# empty one), so it cannot say which project the row is in. A registration
# made before launch_dir existed has nothing else to offer, and the row fell
# into the unknown group (#90). /clear never changes the project: the launch
# id's transcript, same pane and same process, still knows it.
@test "project dir: after /clear, a live id with no transcript yet keeps the launch transcript's project" {
    save_metadata tower_reg-0000
    create_mock_jsonl "-p-one" "reg-0000" "/p/one" >/dev/null
    build_live_id_map
    run session_project_dir tower_reg-0000
    [ "$output" = "/p/one" ]
}

@test "project dir: after /clear, an empty live transcript keeps the launch transcript's project" {
    save_metadata tower_reg-0000
    create_mock_jsonl "-p-one" "reg-0000" "/p/one" >/dev/null
    mkdir -p "$CLAUDE_PROJECTS_DIR/-p-one"
    : >"$CLAUDE_PROJECTS_DIR/-p-one/${LIVE1}.jsonl"
    build_live_id_map
    run session_project_dir tower_reg-0000
    [ "$output" = "/p/one" ]
}

@test "project dir: once the live transcript names a cwd, it wins over the launch transcript" {
    save_metadata tower_reg-0000
    create_mock_jsonl "-p-one" "reg-0000" "/p/one" >/dev/null
    create_mock_jsonl "-p-two" "$LIVE1" "/p/two" >/dev/null
    build_live_id_map
    run session_project_dir tower_reg-0000
    [ "$output" = "/p/two" ]
}

@test "project dir: project rm's count follows a /clear'd session by its recorded live id alone" {
    # project-rm.sh counts without a list build: no LIVE_ID_MAP, only the
    # live_id= written earlier. The session must still count for its project.
    save_metadata tower_reg-0000
    create_mock_jsonl "-p-one" "reg-0000" "/p/one" >/dev/null
    record_live_id tower_reg-0000 "$LIVE1"
    LIVE_ID_MAP=""
    canon_project_dir() { printf '%s\n' "$1"; }
    run project_session_count /p/one
    [ "$output" = "1" ]
}

# --- guards against a wrong live id (#176) ------------------------------------

LIVE2="22222222-2222-4222-8222-222222222222"

@test "live id guard: another registered session's id is not recorded, and the refusal is logged" {
    save_metadata "tower_$LIVE1" "" /p/one
    build_live_id_map
    run grep '^live_id=' "$TOWER_METADATA_DIR/tower_reg-0000.meta"
    [ "$status" -ne 0 ]
    grep -q "live_id not recorded: tower_reg-0000 pane runs $LIVE1, which is tower_$LIVE1" "$TOWER_LOG_FILE"
}

@test "live id guard: an id that is another session's recorded live_id is not recorded" {
    save_metadata tower_other-0000 "" /p/one
    record_live_id tower_other-0000 "$LIVE1"
    build_live_id_map
    run grep '^live_id=' "$TOWER_METADATA_DIR/tower_reg-0000.meta"
    [ "$status" -ne 0 ]
}

@test "live id log: a change is logged with the old id, the new id, pid and tty" {
    build_live_id_map
    grep -q "live_id tower_reg-0000: reg-0000 -> $LIVE1 (pid 501, /dev/pts/7)" "$TOWER_LOG_FILE"
}

@test "shared conversation: two panes on one conversation name each other" {
    session_tmux() {
        case "$1" in
            list-panes) printf 'tower_reg-0000\t/dev/pts/7\ntower_twin-0000\t/dev/pts/8\n' ;;
            *) return 1 ;;
        esac
    }
    ps() { printf ' 501 pts/7\n 503 pts/8\n'; }
    printf '{"pid":503,"sessionId":"%s","cwd":"/p/one","kind":"interactive"}\n' "$LIVE1" >"$CLAUDE_LIVE_SESSIONS_DIR/503.json"
    list_live_claude_processes() { printf '%s\t501\t/p/one\n%s\t503\t/p/one\n' "$LIVE1" "$LIVE1"; }
    build_live_id_map
    [ "$(shared_conversation_with tower_reg-0000)" = tower_twin-0000 ]
    [ "$(shared_conversation_with tower_twin-0000)" = tower_reg-0000 ]
}

@test "shared conversation: a session alone on its conversation shares with nobody" {
    build_live_id_map
    [ -z "$(shared_conversation_with tower_reg-0000)" ]
}

@test "resume guard: a conversation another claude already runs is not resumed again" {
    build_live_id_map
    # tower_reg-0000 is dormant here, but its conversation runs as pid 501
    # elsewhere (another pane resumed it): a second resume would merge them.
    session_tmux() { case "$1" in has-session) return 1 ;; new-session) echo "created" ;; *) echo "tmux $*" ;; esac; }
    _wait_for_shell_ready() { :; }
    _resolve_tower_program() { echo /usr/bin/claude; }
    run start_claude_session tower_reg-0000 "$BATS_TEST_TMPDIR" resume
    [ "$status" -eq 1 ]
    [[ "$output" == *"already running (pid 501)"* ]]
    [[ "$output" != *created* ]]
    grep -q "resume refused: tower_reg-0000 would resume $LIVE1" "$TOWER_LOG_FILE"
}

@test "live id guard: a refusal is logged once, not on every rebuild" {
    save_metadata "tower_$LIVE1" "" /p/one
    build_live_id_map
    build_live_id_map
    build_live_id_map
    [ "$(grep -c "live_id not recorded" "$TOWER_LOG_FILE")" -eq 1 ]
}

@test "live id: an id read from argv (no Claude record) is shown but not recorded" {
    rm -f "$CLAUDE_LIVE_SESSIONS_DIR/501.json"
    build_live_id_map
    [ "$(live_claude_id tower_reg-0000)" = "$LIVE1" ]
    run grep '^live_id=' "$TOWER_METADATA_DIR/tower_reg-0000.meta"
    [ "$status" -ne 0 ]
}

@test "resume guard: a /clear'd process (argv still names the old id) does not block resuming the old one" {
    # pid 501's argv says LIVE2 (it was started with --resume LIVE2), its own
    # record says LIVE1: LIVE2 is not running anywhere.
    list_live_claude_processes() { printf '%s\t501\t/p/one\n' "$LIVE2"; }
    [ -z "$(conversation_running_pid "$LIVE2")" ]
    [ "$(conversation_running_pid "$LIVE1")" = 501 ]
}

@test "copy: a forked process is read as the copy's id, not the source's" {
    local src=33333333-3333-4333-8333-333333333333 new=44444444-4444-4444-8444-444444444444
    bash -c 'sleep 30; :' x --resume "$src" --fork-session --session-id "$new" &
    local pid=$!
    sleep 0.2
    _set_live_session_id "$pid" fallback
    kill "$pid" 2>/dev/null || true
    [ "$LIVE_SESSION_ID" = "$new" ]
}

@test "shared conversation: the Navigator check needs no fork and agrees with the pair lookup" {
    session_tmux() {
        case "$1" in
            list-panes) printf 'tower_reg-0000\t/dev/pts/7\ntower_twin-0000\t/dev/pts/8\n' ;;
            *) return 1 ;;
        esac
    }
    ps() { printf ' 501 pts/7\n 503 pts/8\n'; }
    printf '{"pid":503,"sessionId":"%s","cwd":"/p/one","kind":"interactive"}\n' "$LIVE1" >"$CLAUDE_LIVE_SESSIONS_DIR/503.json"
    list_live_claude_processes() { printf '%s\t501\t/p/one\n%s\t503\t/p/one\n' "$LIVE1" "$LIVE1"; }
    build_live_id_map
    is_conversation_shared tower_reg-0000
    is_conversation_shared tower_twin-0000
    ! is_conversation_shared tower_other-0000
}
