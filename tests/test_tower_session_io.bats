#!/usr/bin/env bats
# `tower list --json`, `tower capture` and `tower send` (#157): the pieces an
# MCP server (or any program) needs to look over every session and talk to
# one, without a terminal and without a question.

bats_require_minimum_version 1.5.0
load 'test_helper'

A="aaaaaaaa-0000-4000-8000-000000000001"
B="bbbbbbbb-0000-4000-8000-000000000002"

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    TOWER="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
    WORK="$CLAUDE_TOWER_TEST_ROOT/work"
    mkdir -p "$WORK"
    # A: dormant, a name with characters JSON has to escape
    create_mock_metadata "tower_$A" 'say "hi" \ back'
    TA=$(create_mock_jsonl s "$A" "$WORK")
    # B: registered, with a live pane running cat (echoes what it receives)
    create_mock_metadata "tower_$B"
    create_mock_jsonl s "$B" "$WORK" >/dev/null
    session_tmux new-session -d -s "tower_$B" -x 120 -y 30 -c "$WORK" "cat"
}

teardown() {
    teardown_test_env
}

# --- list --json -----------------------------------------------------------

@test "list --json: a JSON array with one object per session" {
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    [ "$(jq length <<<"$output")" -eq 2 ]
    local a
    a=$(jq -c --arg id "tower_$A" '.[] | select(.id == $id)' <<<"$output")
    [ "$(jq -r .state <<<"$a")" = dormant ]
    [ "$(jq -r .name <<<"$a")" = 'say "hi" \ back' ]
    [ "$(jq -r .dir <<<"$a")" = "$WORK" ]
    [ "$(jq -r .transcript <<<"$a")" = "$TA" ]
    [ "$(jq -r '.last_activity | type' <<<"$a")" = number ]
    [ "$(jq -r 'has("title") and has("wait")' <<<"$a")" = true ]
}

@test "list --json: a live session carries its wait kind" {
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    local b
    b=$(jq -c --arg id "tower_$B" '.[] | select(.id == $id)' <<<"$output")
    [ "$(jq -r .state <<<"$b")" = active ]
    [ "$(jq -r .wait <<<"$b")" = input ]
}

@test "list --json combines with --state" {
    run --separate-stderr "$TOWER" list --json --state dormant
    [ "$status" -eq 0 ]
    [ "$(jq -r '[.[].id] | join(" ")' <<<"$output")" = "tower_$A" ]
}

@test "list --json with no session is an empty array" {
    rm -f "$CLAUDE_TOWER_METADATA_DIR"/*.meta
    session_tmux kill-server 2>/dev/null || true
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    [ "$(jq length <<<"$output")" -eq 0 ]
}

# --- capture ---------------------------------------------------------------

@test "capture: prints the last lines of a live session's screen" {
    session_tmux send-keys -t "tower_$B" -l "first line"
    session_tmux send-keys -t "tower_$B" Enter
    screen_once_shown "tower_$B" "first line" >/dev/null
    run --separate-stderr "$TOWER" capture "tower_$B"
    [ "$status" -eq 0 ]
    [[ "$output" == *"first line"* ]]
}

@test "capture --lines N keeps only the last N non-empty lines" {
    local i
    for i in 1 2 3 4 5; do
        session_tmux send-keys -t "tower_$B" -l "row $i"
        session_tmux send-keys -t "tower_$B" Enter
    done
    screen_once_shown "tower_$B" "row 5" >/dev/null
    run --separate-stderr "$TOWER" capture "$B" --lines 2
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[1]}" = "row 5" ]
}

@test "capture: a dormant session has no screen, exit 1" {
    run --separate-stderr "$TOWER" capture "tower_$A"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"not running"* ]]
}

@test "capture without an id is a usage error" {
    run --separate-stderr "$TOWER" capture
    [ "$status" -eq 2 ]
}

# --- send ------------------------------------------------------------------

@test "send: types the text into the session and submits it; stdout is the id" {
    run --separate-stderr "$TOWER" send "tower_$B" "hello from tower"
    [ "$status" -eq 0 ]
    [ "$output" = "tower_$B" ]
    # cat echoes the submitted line a second time: proof Enter was pressed
    local screen
    screen=$(screen_once_shown "tower_$B" $'hello from tower\nhello from tower')
    [ "$(grep -c '^hello from tower *$' <<<"$screen")" -eq 2 ]
}

@test "send: text that looks like a tmux key name is sent literally" {
    run --separate-stderr "$TOWER" send "$B" "Enter"
    [ "$status" -eq 0 ]
    local screen
    screen=$(screen_once_shown "tower_$B" $'Enter\nEnter')
    [ "$(grep -c '^Enter *$' <<<"$screen")" -eq 2 ]
}

@test "send: a slash command reaches the session as typed" {
    run --separate-stderr "$TOWER" send "$B" "/tower list"
    [ "$status" -eq 0 ]
    screen=$(screen_once_shown "tower_$B" "/tower list")
    [[ "$screen" == *"/tower list"* ]]
}

@test "send --text-file -: reads the text from stdin" {
    run --separate-stderr bash -c "printf 'from stdin' | '$TOWER' send '$B' --text-file -"
    [ "$status" -eq 0 ]
    screen=$(screen_once_shown "tower_$B" "from stdin")
    [[ "$screen" == *"from stdin"* ]]
}

@test "send: multi-line text arrives as one paste, every line intact" {
    run --separate-stderr "$TOWER" send "$B" $'line one\nline two'
    [ "$status" -eq 0 ]
    screen=$(screen_once_shown "tower_$B" "line two")
    [[ "$screen" == *"line one"* ]]
    [[ "$screen" == *"line two"* ]]
}

@test "send: a dormant session is refused with exit 1 and nothing is started" {
    run --separate-stderr "$TOWER" send "tower_$A" "hello"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"restore"* ]]
    ! session_tmux has-session -t "tower_$A"
}

@test "send: an unknown session is exit 1" {
    run --separate-stderr "$TOWER" send "tower_nope" "hello"
    [ "$status" -eq 1 ]
}

@test "send: empty text is a usage error" {
    run --separate-stderr "$TOWER" send "$B" "   "
    [ "$status" -eq 2 ]
}

@test "send: a session showing a permission prompt is refused, so the text cannot pick an answer" {
    session_tmux send-keys -t "tower_$B" -l "Do you want to proceed? [y/N]"
    session_tmux send-keys -t "tower_$B" Enter
    screen_once_shown "tower_$B" "[y/N]" >/dev/null
    run --separate-stderr "$TOWER" send "$B" "yes please"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"permission"* ]]
    [[ "$(session_tmux capture-pane -p -t "tower_$B")" != *"yes please"* ]]
}

@test "send: a session held at the folder-trust dialog is refused (#194)" {
    # Enter there picks the highlighted "No, exit" and quits Claude.
    session_tmux kill-session -t "tower_$B"
    session_tmux new-session -d -s "tower_$B" -x 120 -y 30 -c "$WORK" \
        "cat '${BATS_TEST_DIRNAME}/fixtures/panes/trust-dialog.txt'; exec cat"
    screen_once_shown "tower_$B" "Esc to cancel" >/dev/null
    run --separate-stderr "$TOWER" send "$B" "hello"
    [ "$status" -eq 1 ]
    [[ "$(session_tmux capture-pane -p -t "tower_$B")" != *"hello"* ]]
}

@test "send --force: sends even while a prompt is on screen" {
    session_tmux send-keys -t "tower_$B" -l "Do you want to proceed? [y/N]"
    session_tmux send-keys -t "tower_$B" Enter
    screen_once_shown "tower_$B" "[y/N]" >/dev/null
    run --separate-stderr "$TOWER" send "$B" "2" --force
    [ "$status" -eq 0 ]
}

@test "send: a trailing ; or \; reaches the session as typed (tmux must not parse it)" {
    run --separate-stderr "$TOWER" send "$B" 'run tests; a\;'
    [ "$status" -eq 0 ]
    screen=$(screen_once_shown "tower_$B" 'run tests; a\;')
    [[ "$screen" == *'run tests; a\;'* ]]
}

@test "send: an id prefix does not reach a different session (exact match only)" {
    session_tmux new-session -d -s "tower_${B}-other" "cat"
    session_tmux kill-session -t "=tower_$B"
    run --separate-stderr "$TOWER" send "tower_$B" "wrong target"
    [ "$status" -eq 1 ]
    [[ "$(session_tmux capture-pane -p -t "=tower_${B}-other")" != *"wrong target"* ]]
}

@test "capture: an id prefix does not read a different session" {
    session_tmux new-session -d -s "tower_${A}-other" "cat"
    run --separate-stderr "$TOWER" capture "tower_$A"
    [ "$status" -eq 1 ]
}

@test "send: a reply that asks 'do you want …?' above the input box is not a prompt (#195)" {
    # Claude's own question is prose; only an on-screen choice can be answered
    # by the text. The pane shows the 2026-12-04 screen, then echoes input.
    local C="cccccccc-0000-4000-8000-000000000004"
    create_mock_metadata "tower_$C"
    session_tmux new-session -d -s "tower_$C" -x 160 -y 30 \
        "bash -c 'cat \"\$1\"; cat' _ '${BATS_TEST_DIRNAME}/fixtures/panes/idle-reply-asks-do-you-want.txt'"
    screen_once_shown "tower_$C" "auto mode on" >/dev/null
    run --separate-stderr "$TOWER" send "$C" "yes, delete them"
    [ "$status" -eq 0 ]
    screen_once_shown "tower_$C" "yes, delete them" >/dev/null
}

@test "send: a prompt that appears after typing stops the Enter" {
    # The pane turns into a permission prompt between the check and Enter:
    # a stub program prints one as soon as it reads any input.
    # Its own session: killing B, the server's only one, would race the
    # server's exit against new-session (seen on CI).
    local C="cccccccc-0000-4000-8000-000000000003"
    create_mock_metadata "tower_$C"
    session_tmux new-session -d -s "tower_$C" -x 120 -y 30 \
        "bash -c 'read -rn1; echo; echo \"Do you want to proceed? [y/N]\"; sleep 30'"
    run --separate-stderr env CLAUDE_TOWER_SEND_ENTER_DELAY=0.5 "$TOWER" send "$C" "hello"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"permission"* ]]
}

# --- attention (#174) --------------------------------------------------------

@test "list --json: every session carries attention, shells and agents" {
    run --separate-stderr "$TOWER" list --json
    [ "$status" -eq 0 ]
    [ "$(jq '[.[] | has("attention") and has("shells") and has("agents") and has("shares_conversation_with")] | all' <<<"$output")" = true ]
    [ "$(jq -r --arg id "tower_$A" '.[] | select(.id == $id) | .attention' <<<"$output")" = dormant ]
    [ "$(jq -r --arg id "tower_$B" '.[] | select(.id == $id) | .attention' <<<"$output")" = needs_reply ]
}

@test "list --json --id: one session, same object as in the full list" {
    run --separate-stderr "$TOWER" list --json --id "$B"
    [ "$status" -eq 0 ]
    [ "$(jq length <<<"$output")" -eq 1 ]
    [ "$(jq -r '.[0].id' <<<"$output")" = "tower_$B" ]
    [ "$(jq -r '.[0].attention' <<<"$output")" = needs_reply ]
}

@test "list --json --id: an unknown session is exit 1" {
    run --separate-stderr "$TOWER" list --json --id "tower_nope"
    [ "$status" -eq 1 ]
}

@test "list --json --id: an id prefix does not reach a different session" {
    run --separate-stderr "$TOWER" list --json --id "${B:0:4}"
    [ "$status" -eq 1 ]
}

@test "list --json --id with --state is a usage error" {
    run --separate-stderr "$TOWER" list --json --id "$B" --state dormant
    [ "$status" -eq 2 ]
}

@test "list --id without --json is a usage error" {
    run --separate-stderr "$TOWER" list --id "$B"
    [ "$status" -eq 2 ]
}
