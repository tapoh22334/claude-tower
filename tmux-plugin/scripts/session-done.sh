#!/usr/bin/env bash
# session-done.sh - `tower done`: mark a session done with a short summary
# (#186), show the summary, or take the mark off.
#
#   tower done --summary TEXT | --summary-file PATH|-   [--session ID]
#   tower done --show  [--session ID]
#   tower done --clear [--session ID]
#
# The summary is what the owner reads in the Navigator, `tower list --json`
# and the MCP server before removing the session: purpose, what was done,
# result. Without --session the target is the Tower session whose pane this
# runs in, as for `tower rename`. On success the session id is the only thing
# on stdout (--show prints the summary instead). Exit 2 for a usage error, 1
# when the session is not registered (or, for --show, not done). Never asks.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-done.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    cat >&2 <<'EOF'
Usage: tower done --summary TEXT [--session <id>]
       tower done --summary-file PATH|- [--session <id>]
       tower done --show [--session <id>]
       tower done --clear [--session <id>]
EOF
}

MODE=mark
SUMMARY=""
SUMMARY_FILE=""
SESSION=""
_need_arg() {
    if [[ $2 -lt 2 ]]; then
        handle_error "$1 needs a value"
        usage
        exit 2
    fi
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        --summary)
            _need_arg "$1" $#
            SUMMARY="$2"
            shift
            ;;
        --summary-file)
            _need_arg "$1" $#
            SUMMARY_FILE="$2"
            shift
            ;;
        --session)
            _need_arg "$1" $#
            SESSION="$2"
            shift
            ;;
        --show) MODE=show ;;
        --clear) MODE=clear ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            handle_error "Unknown argument: $1"
            usage
            exit 2
            ;;
    esac
    shift
done

if [[ "$MODE" == mark ]]; then
    if [[ -n "$SUMMARY_FILE" && -n "$SUMMARY" ]]; then
        handle_error "--summary and --summary-file cannot be combined"
        exit 2
    fi
    if [[ -n "$SUMMARY_FILE" ]]; then
        if [[ "$SUMMARY_FILE" == - ]]; then
            SUMMARY=$(cat)
        elif ! SUMMARY=$(<"$SUMMARY_FILE"); then
            handle_error "Cannot read $SUMMARY_FILE"
            exit 2
        fi
    fi
    if [[ -z "${SUMMARY//[[:space:]]/}" ]]; then
        handle_error "A summary is required (--summary or --summary-file)"
        usage
        exit 2
    fi
elif [[ -n "$SUMMARY$SUMMARY_FILE" ]]; then
    handle_error "--$MODE takes no summary"
    exit 2
fi

if [[ -z "$SESSION" ]]; then
    if ! SESSION=$(current_tower_session); then
        handle_error "Not inside a Tower session: use --session <id> (see 'tower list')"
        exit 2
    fi
fi
if ! SESSION=$(ensure_tower_prefix "$SESSION"); then
    handle_error "Invalid session id: $SESSION"
    exit 2
fi

if ! has_metadata "$SESSION"; then
    handle_error "Session not registered: $SESSION"
    exit 1
fi

case "$MODE" in
    show)
        if ! session_done_summary "$SESSION"; then
            handle_error "Session is not done: $SESSION"
            exit 1
        fi
        exit 0
        ;;
    clear)
        clear_session_done "$SESSION"
        handle_success "Done mark cleared for ${SESSION#tower_}" >&2
        ;;
    mark)
        # Where its conversation stands now: a prompt written after this
        # point means new work, and takes the mark off (session_done_refresh).
        # Bare call: it sets globals.
        build_live_id_map
        jsonl=$(find_session_jsonl "$(live_claude_id "$SESSION")" 2>/dev/null) || jsonl=""
        # Marking it again changes the summary; it is not news for the conductor.
        if session_done_current "$SESSION"; then was_done=1; else was_done=0; fi
        if ! mark_session_done "$SESSION" "$SUMMARY" "$jsonl"; then
            handle_error "Could not write the summary for $SESSION"
            exit 1
        fi
        handle_success "Marked done: ${SESSION#tower_}" >&2
        renew=false
        if ((was_done)); then renew=true; fi
        session_event "done" "$SESSION" ",\"renew\":$renew"
        # Its group's conductor hears about it (#239), from another process.
        # Its processes end once nothing would be lost by it (#271).
        if session_tmux has-session -t "=$SESSION" 2>/dev/null; then stop_done_queue "$SESSION"; fi
        if ((!was_done)); then group_notice_done "$SESSION" "$SUMMARY" || true; fi
        ;;
esac
echo "$SESSION"
