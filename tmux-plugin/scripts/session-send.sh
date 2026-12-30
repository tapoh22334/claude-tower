#!/usr/bin/env bash
# session-send.sh - `tower send`: type a message into a running session and
# submit it (#157). A slash command (`/<skill> ...`) is just text that
# starts with a slash, so it goes the same way.
#
#   tower send <id> <text>
#   tower send <id> --text-file <path|->
#   add --force to send while a permission prompt or a question is on screen
#
# On success the session id is the only thing on stdout. Exit 2 for a usage
# error, 1 when the session is unknown, not running, showing a prompt, or did
# not come up, 3
# when the text was typed but not submitted (it is in the session's input).
#
# What is refused, and why:
# - A dormant session, unless it is marked done. Starting it as a side effect
#   would surprise whoever reads the list; `tower restore` is the explicit
#   way. Tower itself stopped the done one (#271), so it starts it again.
# - A session waiting at a permission prompt or a numbered question. Typed
#   text lands in that menu, where a digit or "y" picks an answer nobody
#   meant to give. --force is for when picking the answer is the point.
# A busy session is not refused: Claude queues what is typed while it works
# and takes it when the turn ends.
#
# What is typed: the text goes through a tmux buffer filled from stdin and
# is pasted as one bracketed paste. Passed as an argument instead, tmux reads
# a trailing ";" as its own command separator and drops it, and turns "\;"
# into ";". The paste also keeps several lines one message rather than one
# submission per line. Enter follows after a short pause: sent together with
# the text, Claude can take the Enter as part of the input and leave the
# message unsent. Just before Enter the screen is checked again: a busy
# session can raise a permission prompt in that pause, and Enter would then
# pick its default answer.
#
# Every target is "=<id>": tmux otherwise falls back to a prefix match, and
# a cut-short id would type into whichever session happens to start with it.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-send.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    cat >&2 <<'USAGE'
Usage: tower send <id> <text> [--force]
       tower send <id> --text-file <path|-> [--force]
USAGE
}

SESSION=""
TEXT=""
HAVE_TEXT=0
TEXT_FILE=""
FORCE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --text-file)
            if [[ -z "${2:-}" ]]; then
                handle_error "--text-file needs a path (- for stdin)"
                exit 2
            fi
            TEXT_FILE="$2"
            shift
            ;;
        --force) FORCE=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            if [[ -z "$SESSION" ]]; then
                SESSION="$1"
            elif ((HAVE_TEXT)); then
                handle_error "Give the text as one argument (quote it), or use --text-file"
                exit 2
            else
                TEXT="$1"
                HAVE_TEXT=1
            fi
            ;;
    esac
    shift
done

if [[ -z "$SESSION" ]]; then
    usage
    exit 2
fi
if [[ -n "$TEXT_FILE" ]]; then
    if ((HAVE_TEXT)); then
        handle_error "Give either the text or --text-file, not both"
        exit 2
    fi
    if [[ "$TEXT_FILE" == "-" ]]; then
        TEXT=$(cat)
    elif [[ -r "$TEXT_FILE" ]]; then
        TEXT=$(<"$TEXT_FILE")
    else
        handle_error "Cannot read $TEXT_FILE"
        exit 2
    fi
fi
if [[ -z "${TEXT//[[:space:]]/}" ]]; then
    handle_error "Nothing to send: the text is empty"
    usage
    exit 2
fi

if ! SESSION=$(ensure_tower_prefix "$SESSION"); then
    handle_error "Invalid session id: $SESSION"
    exit 2
fi

# Held to the end: a stop must not come between the look and the Enter.
WAS_DONE=0
if is_session_done "$SESSION"; then
    WAS_DONE=1
    # Longer than another send needs to start it. Going on without the lock
    # would type into a program that is still coming up.
    if ! session_lock "$SESSION" 75 && command -v flock >/dev/null 2>&1; then
        handle_error "Not sent: Tower is busy with $SESSION. Nothing was typed; send again in a minute"
        exit 1
    fi
fi
if ! session_tmux has-session -t "=$SESSION" 2>/dev/null; then
    if has_metadata "$SESSION" && session_done_current "$SESSION"; then
        # Said before it is done: nothing else shows for up to a minute.
        echo "Starting ${SESSION#tower_} again to send to it (up to a minute)..." >&2
        if ! session_start_for_send "$SESSION"; then
            handle_error "Not sent: $SESSION was stopped, and $START_WHY. Nothing was typed. Look with 'tower capture $SESSION', answer it in the Navigator if it asks, then send again"
            exit 1
        fi
    elif has_metadata "$SESSION"; then
        handle_error "Session is not running: $SESSION (run 'tower restore $SESSION' first)"
        exit 1
    else
        handle_error "Session not found: $SESSION"
        exit 1
    fi
elif ((WAS_DONE && !FORCE)) && ! session_has_input "$SESSION" && ! session_start_for_send "$SESSION"; then
    handle_error "Not sent: in $SESSION, $START_WHY. Nothing was typed. Look with 'tower capture $SESSION' or open it in the Navigator, then send again"
    exit 1
fi

if ((!FORCE)); then
    wait_kind=$(get_wait_state "$SESSION" 2>/dev/null) || wait_kind=""
    case "$wait_kind" in
        permission | question)
            handle_error "Session is showing a $wait_kind prompt; the text would answer it. Read it with 'tower capture $SESSION', or pass --force"
            exit 1
            ;;
    esac
fi

target="=${SESSION}:^"
buffer="tower-send-$$"
if ! printf '%s' "$TEXT" | session_tmux load-buffer -b "$buffer" - ||
    ! session_tmux paste-buffer -p -d -b "$buffer" -t "$target"; then
    session_tmux delete-buffer -b "$buffer" 2>/dev/null
    handle_error "Could not type into $SESSION"
    exit 1
fi
sleep "${CLAUDE_TOWER_SEND_ENTER_DELAY:-0.3}"

# The typed text is on screen too, and may itself read like a prompt ("do
# you want ..."), so it is taken out before the screen is classified.
if ((!FORCE)); then
    screen=$(session_tmux capture-pane -t "$target" -p 2>/dev/null | grep -v '^$') || screen=
    first_line="${TEXT%%$'\n'*}"
    [[ -n "${first_line//[[:space:]]/}" ]] && screen="${screen//"$first_line"/}"
    wait_kind=$(classify_pane_wait "$screen")
    case "$wait_kind" in
        permission | question)
            handle_error "A $wait_kind prompt appeared while typing; Enter was not pressed. The text is in the session's input. Read it with 'tower capture $SESSION'"
            exit 3
            ;;
    esac
fi

# Scrolled back (copy mode), the pane would keep the Enter for tmux and the
# text would stay in the input.
if [[ "$(session_tmux display-message -p -t "$target" '#{pane_in_mode}' 2>/dev/null)" == [1-9]* ]]; then
    session_tmux send-keys -t "$target" -X cancel 2>/dev/null
fi
# Marked only now: a text left in the input is not a prompt yet. The hook
# runs as soon as it is submitted, also while Claude is busy, so the mark is
# short: a built-in command (/compact) uses none, and the person may be next.
session_sender_mark "$SESSION" 15
if ! session_tmux send-keys -t "$target" Enter; then
    session_sender_clear "$SESSION"
    handle_error "Could not submit the text in $SESSION"
    exit 3
fi

# Its screen shows the turn a moment later; until then this says so.
if ((WAS_DONE)); then session_touch "$SESSION"; fi

# New work: the session is no longer done (#186). Asking it to close is
# not new work (#232).
prompt_closes_session "$TEXT" || clear_session_done "$SESSION"
handle_success "Sent to ${SESSION#tower_}" >&2
echo "$SESSION"
