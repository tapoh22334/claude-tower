#!/usr/bin/env bats
# lib/group-notices.sh (#239): when a notice may be typed into a conductor's
# session, beyond the scenarios of test_acceptance_011_cli.bats.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
A="tower_aaaaaaaa-0000-4000-8000-0000000000a1"
B="tower_bbbbbbbb-0000-4000-8000-0000000000b2"
NBSP=$'\xc2\xa0'

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    export CLAUDE_TOWER_NOTICE_INTERVAL=1
    unset TMUX TMUX_PANE
    LOG="$CLAUDE_TOWER_TEST_ROOT/conductor.log"
    FAKE="$TEST_DIR/fixtures/fake-conductor.sh"
    create_mock_metadata "$A" "lead"
    create_mock_metadata "$B" "child"
}

teardown() { teardown_test_env; }

_group() {
    GID=$("$T" group new G --conductor "$A" 2>/dev/null)
    "$T" group join G --session "$B" 2>/dev/null
    NOTICES="$TOWER_METADATA_DIR/$GID.notices"
}

_told() {
    local i
    for ((i = 0; i < 100; i++)); do
        grep -qF -- "$1" "$LOG" 2>/dev/null && return 0
        sleep 0.1
    done
    session_tmux capture-pane -p -t "=$A:"
    return 1
}

@test "input box: typed text is not empty, a suggestion is, also under the cursor" {
    pane_input_empty "❯$NBSP"$'\n'"──"
    pane_input_empty $'\e[39m❯'"$NBSP"$'\e[2mTry "x"\e[0m\n──'
    pane_input_empty $'❯'"$NBSP"$'\e[7mT\e[27m\e[2mry "x"\e[0m\n──'
    pane_input_empty $'❯'"$NBSP"$'\e[7mT\e[0;2mry "x"\e[0m\n──'
    run ! pane_input_empty "❯${NBSP}half a sentence"$'\n'"──"
    run ! pane_input_empty $'❯'"$NBSP"$'\e[7mT\e[27mry this\n──'
    run ! pane_input_empty $'❯'"$NBSP"$'\e[7mT\e[27m\n──'
    run ! pane_input_empty "no box here"
}

@test "a program that ended leaves its box on the screen: nothing is typed into the shell" {
    _group
    create_mock_metadata "$B" 'fix $(touch PWNED) thing'
    session_tmux new-session -d -s "$A" -x 160 -y 20 -c "$CLAUDE_TOWER_TEST_ROOT" "bash --norc"
    session_tmux send-keys -t "=$A:" "clear; printf '──\n❯\\xc2\\xa0\n──\n'" Enter
    screen_once_shown "$A" "──" >/dev/null
    pane_input_empty "$(session_tmux capture-pane -e -p -t "=$A:")"
    "$T" done --session "$B" --summary x 2>/dev/null
    sleep 3
    [ -s "$NOTICES" ]
    [ ! -e "$CLAUDE_TOWER_TEST_ROOT/PWNED" ]
    [[ "$(session_tmux capture-pane -p -t "=$A:")" != *"[tower]"* ]]
}

@test "a conductor whose pane is scrolled back gets the notice when it is not" {
    _group
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG'"
    screen_once_shown "$A" "❯" >/dev/null
    session_tmux copy-mode -t "=$A:"
    "$T" done --session "$B" --summary x 2>/dev/null
    sleep 3
    [ ! -e "$LOG" ]
    [ -s "$NOTICES" ]
    [ "$(session_tmux display-message -p -t "=$A:" '#{pane_in_mode}')" = 1 ]
    session_tmux send-keys -t "=$A:" -X cancel
    _told 'Session "child"'
}

@test "tower send to a scrolled-back pane submits the text" {
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG'"
    screen_once_shown "$A" "❯" >/dev/null
    session_tmux copy-mode -t "=$A:"
    "$T" send "$A" "hello there" 2>/dev/null
    _told "hello there"
}

@test "a prompt that comes up while the notice is typed: it is submitted once, afterwards" {
    _group
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG' raise"
    screen_once_shown "$A" "❯" >/dev/null
    CLAUDE_TOWER_SEND_ENTER_DELAY=1 "$T" done --session "$B" --summary x 2>/dev/null
    screen_once_shown "$A" "Do you want to proceed" >/dev/null
    sleep 2
    [ ! -e "$LOG" ]
    [ -s "$NOTICES" ]
    touch "$LOG.answered"
    _told 'Session "child"'
    sleep 3
    [ "$(grep -c 'Session "child"' "$LOG")" -eq 1 ]
    [ ! -e "$NOTICES" ]
}

@test "a notice whose keys the prompt took is sent again" {
    _group
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG' swallow"
    screen_once_shown "$A" "❯" >/dev/null
    CLAUDE_TOWER_SEND_ENTER_DELAY=1 "$T" done --session "$B" --summary x 2>/dev/null
    screen_once_shown "$A" "Do you want to proceed" >/dev/null
    sleep 2
    touch "$LOG.answered"
    _told 'Session "child"'
}

@test "a conductor started anew before the notice was submitted is told" {
    _group
    session_tmux new-session -d -s keep "sleep 60"
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG' raise"
    screen_once_shown "$A" "❯" >/dev/null
    CLAUDE_TOWER_SEND_ENTER_DELAY=1 "$T" done --session "$B" --summary x 2>/dev/null
    screen_once_shown "$A" "Do you want to proceed" >/dev/null
    sleep 2
    [ -s "$NOTICES" ]
    session_tmux kill-session -t "=$A"
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG'"
    _told 'Session "child"'
}

@test "a notice sent again does not keep the next one, with the same words, from arriving" {
    _group
    session_tmux new-session -d -s "$A" -x 160 -y 20 "'$FAKE' '$LOG' swallow"
    screen_once_shown "$A" "❯" >/dev/null
    CLAUDE_TOWER_SEND_ENTER_DELAY=1 "$T" done --session "$B" --summary x 2>/dev/null
    screen_once_shown "$A" "Do you want to proceed" >/dev/null
    sleep 2
    touch "$LOG.answered"
    _told 'Session "child"'
    clear_session_done "$B"
    "$T" done --session "$B" --summary y 2>/dev/null
    local i
    for ((i = 0; i < 100; i++)); do
        [ "$(grep -c 'Session "child"' "$LOG")" -lt 2 ] || break
        sleep 0.1
    done
    [ "$(grep -c 'Session "child"' "$LOG")" -eq 2 ]
}

@test "a typed notice: Enter only when the input is exactly it, sent again when the input is empty" {
    keys=0
    session_tmux() {
        case "$1" in
            send-keys) keys=$((keys + 1)) ;;
            capture-pane) printf '> [tower] one\n' ;;
        esac
    }
    NOTICE_TYPED='[tower] one'
    LEAD_SCREEN="❯${NBSP}[Pasted text #1]"$'\n──'
    run _typed_notice_settle "$A"
    [ "$status" -eq 1 ]
    LEAD_SCREEN="❯${NBSP}[tower] one and more"$'\n──'
    run _typed_notice_settle "$A"
    [ "$status" -eq 1 ]
    # The words further up on the pane are an earlier notice's, not proof.
    LEAD_SCREEN="❯${NBSP}"$'\n──'
    run _typed_notice_settle "$A"
    [ "$status" -eq 2 ]
    LEAD_SCREEN="❯${NBSP}[tower] one"$'\n──'
    _typed_notice_settle "$A"
    [ "$keys" -eq 1 ]
}

@test "the deliverer keeps neither the caller's directory nor its files" {
    _group
    exec 7>"$CLAUDE_TOWER_TEST_ROOT/held"
    "$T" done --session "$B" --summary x 2>/dev/null
    exec 7>&-
    sleep 1
    pid=$(ps -eo pid=,args= | awk -v g="$GID" 'index($0, "group-deliver.sh " g) && !/awk/ { print $1; exit }')
    [ -n "$pid" ]
    [ "$(readlink "/proc/$pid/cwd")" = / ]
    ! readlink /proc/"$pid"/fd/* | grep -qF held
}
