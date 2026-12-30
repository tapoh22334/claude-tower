#!/usr/bin/env bats
# A session that finished its work carries a done mark and a short summary
# (#186) until the owner has read it and removed the session. The mark is a
# file beside the session's metadata, like the new-session mark.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
A="aaaaaaaa-0000-4000-8000-0000000000d1"
B="bbbbbbbb-0000-4000-8000-0000000000d2"
SUMMARY=$'目的: done を作る\nやったこと: CLI と表示\n結果: マージ済み'

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    WORK="$CLAUDE_TOWER_TEST_ROOT/work"
    mkdir -p "$WORK"
    create_mock_metadata "tower_$A"
    create_mock_jsonl s "$A" "$WORK" >/dev/null
}

teardown() {
    teardown_test_env
}

# --- lib ----------------------------------------------------------------------

@test "mark_session_done: the summary reads back and the session is done" {
    mark_session_done "tower_$A" "$SUMMARY"
    is_session_done "tower_$A"
    [ "$(session_done_summary "tower_$A")" = "$SUMMARY" ]
}

@test "mark_session_done: an unregistered session is refused and nothing is written" {
    run mark_session_done "tower_nope" "x"
    [ "$status" -ne 0 ]
    [ ! -e "$TOWER_METADATA_DIR/tower_nope.done" ]
}

@test "mark_session_done leaves the metadata file untouched" {
    local before
    before=$(cat "$TOWER_METADATA_DIR/tower_$A.meta")
    mark_session_done "tower_$A" "$SUMMARY"
    [ "$(cat "$TOWER_METADATA_DIR/tower_$A.meta")" = "$before" ]
}

@test "session_done_at: epoch seconds of the mark, 0 when not done" {
    [ "$(session_done_at "tower_$A")" = 0 ]
    mark_session_done "tower_$A" "$SUMMARY"
    local at now
    at=$(session_done_at "tower_$A")
    now=$(date +%s)
    ((at > now - 60 && at <= now))
}

@test "clear_session_done removes the mark" {
    mark_session_done "tower_$A" "$SUMMARY"
    clear_session_done "tower_$A"
    run is_session_done "tower_$A"
    [ "$status" -ne 0 ]
}

@test "delete_metadata removes the done mark with the session" {
    mark_session_done "tower_$A" "$SUMMARY"
    delete_metadata "tower_$A"
    [ ! -e "$TOWER_METADATA_DIR/tower_$A.done" ]
}

# --- tower done ---------------------------------------------------------------

@test "done --summary-file -: marks the session; stdout is the id alone" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary-file - <<<"$SUMMARY"
    [ "$status" -eq 0 ]
    [ "$output" = "tower_$A" ]
    [ "$(session_done_summary "tower_$A")" = "$SUMMARY" ]
}

@test "done --summary: accepts the bare uuid" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "$A" --summary "short"
    [ "$status" -eq 0 ]
    [ "$(session_done_summary "tower_$A")" = "short" ]
}

@test "done --show prints the summary; a session not done is exit 1" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --show --session "tower_$A"
    [ "$status" -eq 1 ]
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --show --session "tower_$A"
    [ "$status" -eq 0 ]
    [ "$output" = "$SUMMARY" ]
}

@test "done --clear removes the mark" {
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --clear --session "tower_$A"
    [ "$status" -eq 0 ]
    run ! is_session_done "tower_$A"
}

@test "done: an empty summary is a usage error and marks nothing" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary "  "
    [ "$status" -eq 2 ]
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A"
    [ "$status" -eq 2 ]
    run ! is_session_done "tower_$A"
}

@test "done: an unregistered session is exit 1" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$B" --summary x
    [ "$status" -eq 1 ]
}

@test "done: outside a Tower pane without --session exits 2 and says so" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --summary x
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--session"* ]]
}

@test "done: inside a Tower pane the calling session is the target" {
    session_tmux new-session -d -s "tower_$A" "sleep 30"
    local pane sock
    pane=$(session_tmux display-message -p -t "tower_$A" '#{pane_id}')
    sock=$(session_tmux display-message -p -t "tower_$A" '#{socket_path}')
    run --separate-stderr env TMUX="$sock,1,0" TMUX_PANE="$pane" "$T" "done" --summary "from inside"
    [ "$status" -eq 0 ]
    [ "$output" = "tower_$A" ]
    [ "$(session_done_summary "tower_$A")" = "from inside" ]
}

# --- tower list -----------------------------------------------------------------

@test "list --json: done, done_at and summary" {
    create_mock_metadata "tower_$B"
    create_mock_jsonl s "$B" "$WORK" >/dev/null
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr "$T" list --json
    [ "$status" -eq 0 ]
    local a b
    a=$(jq -c --arg id "tower_$A" '.[] | select(.id == $id)' <<<"$output")
    b=$(jq -c --arg id "tower_$B" '.[] | select(.id == $id)' <<<"$output")
    [ "$(jq -r .done <<<"$a")" = true ]
    [ "$(jq -r .summary <<<"$a")" = "$SUMMARY" ]
    [ "$(jq -r '.done_at > 0' <<<"$a")" = true ]
    [ "$(jq -r .done <<<"$b")" = false ]
    [ "$(jq -r .done_at <<<"$b")" = 0 ]
    [ "$(jq -r .summary <<<"$b")" = "" ]
}

@test "list --done: only done sessions, ids one per line" {
    create_mock_metadata "tower_$B"
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr "$T" list --done
    [ "$status" -eq 0 ]
    [ "$output" = "tower_$A" ]
    run --separate-stderr "$T" list --json --done
    [ "$(jq -r '[.[].id] | join(" ")' <<<"$output")" = "tower_$A" ]
}

@test "list (pretty): a done session shows ✔" {
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr "$T" list
    [ "$status" -eq 0 ]
    [[ "$output" == *"✔ ${A}"* ]]
}

# A program that shows Claude's input box: nothing is typed into a done
# session that shows none (#271).
AT_INPUT="printf '\\033[39m❯\\302\\240\\n────\\n'; exec cat"

# --- tower send / delete ----------------------------------------------------------

@test "send: a new message takes the done mark off" {
    session_tmux new-session -d -s "tower_$A" -x 120 -y 30 -c "$WORK" "$AT_INPUT"
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env CLAUDE_TOWER_SEND_ENTER_DELAY=0 "$T" send "tower_$A" "more work"
    [ "$status" -eq 0 ]
    run ! is_session_done "tower_$A"
}

@test "send: a refused send keeps the done mark" {
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr "$T" send "tower_$A" "more work"
    [ "$status" -eq 1 ]
    is_session_done "tower_$A"
}

# --- Navigator ------------------------------------------------------------------

_run_nav() {
    run bash -c '
        export CLAUDE_TOWER_METADATA_DIR="'"$CLAUDE_TOWER_METADATA_DIR"'"
        export CLAUDE_PROJECTS_DIR="'"$CLAUDE_PROJECTS_DIR"'"
        export CLAUDE_TOWER_NAV_SOCKET="donemark-nav-$$"
        export CLAUDE_TOWER_SESSION_SOCKET="donemark-sess-$$"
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
        is_session_unread() { return 1; }
        '"$1"'
        build_session_list
        printf "%s\n" "${SESSION_DISPLAYS[@]}" | sed -E "s/\x1b\[[0-9;?]*[a-zA-Z]//g"
    '
}

@test "build_session_list: a done idle session shows ✔" {
    _run_nav '
        list_all_sessions() { echo "tower_x:active"; }
        is_session_done() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✔ t-x"* ]]
}

@test "build_session_list: ✔ wins over ✚ and over the spinner" {
    _run_nav '
        list_all_sessions() { echo "tower_x:busy"; }
        is_session_new() { return 0; }
        is_session_done() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✔ t-x"* ]]
    [[ "$output" != *"✚"* ]]
}

@test "build_session_list: a dormant done session shows ✔" {
    _run_nav '
        list_all_sessions() { echo "tower_x:dormant"; }
        is_session_done() { return 0; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"✔ t-x"* ]]
}

@test "build_session_list: a session that is not done keeps its icon" {
    _run_nav '
        list_all_sessions() { echo "tower_x:dormant"; }
        is_session_done() { return 1; }
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"○ t-x"* ]]
}

@test "view: the done card shows the summary" {
    mark_session_done "tower_$A" "$SUMMARY"
    run bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/scripts/navigator-view.sh"
        clear() { :; }
        show_done_card "tower_'"$A"'"
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"done を作る"* ]]
    [[ "$output" == *"マージ済み"* ]]
}

@test "view_shows_done_card: only while the list has focus" {
    mark_session_done "tower_$A" "$SUMMARY"
    set_nav_focus list
    view_shows_done_card "tower_$A"
    set_nav_focus view
    run view_shows_done_card "tower_$A"
    [ "$status" -ne 0 ]
    set_nav_focus list
    run view_shows_done_card "tower_$B"
    [ "$status" -ne 0 ]
}

# --- new work takes the mark off (session_done_refresh) ----------------------

_transcript() { find_session_jsonl "$A"; }

@test "done: a prompt typed after the mark takes it off" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"次はこれをやって"}}' >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "" ]
    run ! is_session_done "tower_$A"
}

@test "done: Claude's report, tool results and notifications after the mark keep it" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    {
        echo '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"報告です"}]}}'
        echo '{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]}}'
        echo '{"type":"user","isMeta":true,"message":{"role":"user","content":"meta"}}'
        echo '{"type":"user","message":{"role":"user","content":"<task-notification>done</task-notification>"}}'
    } >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "tower_$A" ]
}

@test "done: another conversation in the session (/clear) takes it off" {
    local other="cccccccc-0000-4000-8000-0000000000d3"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    local f
    f=$(create_mock_jsonl s "$other" "$WORK")
    session_done_refresh "tower_$A" "$f"
    run ! is_session_done "tower_$A"
}

@test "done: a mark with no transcript recorded is left alone" {
    mark_session_done "tower_$A" "$SUMMARY"
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"more"}}' >>"$(_transcript)"
    session_done_refresh "tower_$A" "$(_transcript)"
    is_session_done "tower_$A"
}

@test "done: the summary reads back without the header" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary-file - <<<"$SUMMARY"
    [ "$status" -eq 0 ]
    grep -q '^offset=' "$TOWER_METADATA_DIR/tower_$A.done"
    [ "$(session_done_summary "tower_$A")" = "$SUMMARY" ]
}


# --- closing a done session is not new work (#232) -------------------------
# A full-auto session runs safe-close itself and marks itself done. When the
# owner then sends /safe-close as well, that prompt used to take the mark
# off, the second safe-close found nothing left to do and did not mark it
# again, and the row fell back to ✚ (never opened) or a blank icon.

# The entries Claude Code writes for a typed /safe-close: the command, then
# the skill's text as a meta entry.
_safe_close_entries() {
    local args="${1:-}"
    local cmd='<command-message>safe-close</command-message>\n<command-name>/safe-close</command-name>'
    [[ -n "$args" ]] && cmd+="\n<command-args>${args}</command-args>"
    printf '%s\n' '{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"'"$cmd"'"}}'
    printf '%s\n' '{"type":"user","isMeta":true,"message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /home/u/.claude/skills/safe-close"}]}}'
}

@test "done: a /safe-close typed after the mark keeps it" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    _safe_close_entries >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "tower_$A" ]
}

@test "done: /safe-close with arguments keeps it too" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    _safe_close_entries "このチケットで閉じたい" >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "tower_$A" ]
}

@test "done: /safe-close as plain text keeps it" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"/safe-close"}}' >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "tower_$A" ]
}

@test "done: another slash command after the mark still takes it off" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    printf '%s\n' '{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"<command-message>compute</command-message>\n<command-name>/compute</command-name>"}}' >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "" ]
}

@test "done: a prompt after the /safe-close still takes it off" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    _safe_close_entries >>"$(_transcript)"
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"やっぱり続けて"}}' >>"$(_transcript)"
    run --separate-stderr "$T" list --done
    [ "$output" = "" ]
}

@test "send: /safe-close keeps the done mark" {
    session_tmux new-session -d -s "tower_$A" -x 120 -y 30 -c "$WORK" "$AT_INPUT"
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env CLAUDE_TOWER_SEND_ENTER_DELAY=0 "$T" send "tower_$A" "/safe-close"
    [ "$status" -eq 0 ]
    is_session_done "tower_$A"
}

@test "send: another command that starts with /safe-close takes the mark off" {
    session_tmux new-session -d -s "tower_$A" -x 120 -y 30 -c "$WORK" "$AT_INPUT"
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env CLAUDE_TOWER_SEND_ENTER_DELAY=0 "$T" send "tower_$A" "/safe-closer"
    [ "$status" -eq 0 ]
    run ! is_session_done "tower_$A"
}

@test "send: /safe-close after a space is not the command and takes the mark off" {
    session_tmux new-session -d -s "tower_$A" -x 120 -y 30 -c "$WORK" "$AT_INPUT"
    mark_session_done "tower_$A" "$SUMMARY"
    run --separate-stderr env CLAUDE_TOWER_SEND_ENTER_DELAY=0 "$T" send "tower_$A" " /safe-close"
    [ "$status" -eq 0 ]
    run ! is_session_done "tower_$A"
}

@test "Navigator: a never-opened session that marked itself done and was then sent /safe-close shows ✔, not ✚" {
    mark_session_new "tower_$A"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" "done" --session "tower_$A" --summary x
    [ "$status" -eq 0 ]
    _safe_close_entries >>"$(_transcript)"
    run bash -c '
        export CLAUDE_TOWER_METADATA_DIR="'"$CLAUDE_TOWER_METADATA_DIR"'"
        export CLAUDE_PROJECTS_DIR="'"$CLAUDE_PROJECTS_DIR"'"
        export CLAUDE_HISTORY_FILE="'"$CLAUDE_HISTORY_FILE"'"
        export CLAUDE_TOWER_NAV_SOCKET="donemark-nav-$$"
        export CLAUDE_TOWER_SESSION_SOCKET="donemark-sess-$$"
        source "'"$PROJECT_ROOT"'/tmux-plugin/scripts/navigator-list.sh"
        set +e
        tput() { case "$1" in cols) echo 80 ;; lines) echo 24 ;; ed) printf "" ;; *) command tput "$@" 2>/dev/null ;; esac; }
        _session_label() { echo "t-${1#tower_}"; }
        mark_session_seen() { :; }
        init_session_seen() { :; }
        count_unregistered_processes_in_dir() { echo 0; }
        count_active_subagents() { echo 0; }
        is_session_unread() { return 1; }
        list_all_sessions() { echo "tower_'"$A"':active"; }
        build_session_list
        printf "%s\n" "${SESSION_DISPLAYS[@]}" | sed -E "s/\x1b\[[0-9;?]*[a-zA-Z]//g"
    '
    [ "$status" -eq 0 ]
    # ⎇ may stand between: the test's work dir sits inside this repository.
    [[ "$output" == *"✔ "*"t-$A"* ]]
    [[ "$output" != *"✚"* ]]
    is_session_new "tower_$A"
}
