#!/usr/bin/env bash
# session-capture.sh - `tower capture`: print the end of a session's screen
# (#157), so a program can read what a running session is showing without
# attaching to it.
#
#   tower capture <id> [--lines N]
#
# Prints the last N non-empty lines (default 40) of the window Claude runs
# in. Exit 2 for a usage error, 1 when the session is not running (a dormant
# session has no screen; its transcript is in `tower list --long`).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-capture.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    echo "Usage: tower capture <id> [--lines N]" >&2
}

SESSION=""
LINES_WANTED=40
while [[ $# -gt 0 ]]; do
    case "$1" in
        --lines | -n)
            if [[ ! "${2:-}" =~ ^[1-9][0-9]*$ ]]; then
                handle_error "--lines needs a positive number"
                exit 2
            fi
            LINES_WANTED="$2"
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        -*)
            handle_error "Unknown option: $1"
            usage
            exit 2
            ;;
        *)
            if [[ -n "$SESSION" ]]; then
                handle_error "Only one session can be given"
                exit 2
            fi
            SESSION="$1"
            ;;
    esac
    shift
done

if [[ -z "$SESSION" ]]; then
    usage
    exit 2
fi
if ! SESSION=$(ensure_tower_prefix "$SESSION"); then
    handle_error "Invalid session id: $SESSION"
    exit 2
fi

if ! session_tmux has-session -t "=$SESSION" 2>/dev/null; then
    handle_error "Session is not running: ${SESSION} (dormant sessions have no screen)"
    exit 1
fi

# "=" makes the id an exact match (tmux otherwise accepts a prefix, and a
# cut-short id would read some other session). ":^" is the first window, where Claude runs; Tile/Tail add windows of
# their own (see the note above pane_shows_working in claude-sessions.sh).
# -J joins wrapped lines so a long line reads as one.
screen=$(session_tmux capture-pane -t "=${SESSION}:^" -p -J -S -200 2>/dev/null) || {
    handle_error "Cannot read the screen of $SESSION"
    exit 1
}
# tmux 3.2 keeps the trailing blanks of a -J line; strip them so a line
# reads the same on every tmux.
printf '%s\n' "$screen" | sed 's/[[:space:]]*$//' | grep -v '^$' | tail -n "$LINES_WANTED"
exit 0
