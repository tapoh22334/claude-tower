#!/usr/bin/env bash
# session-list.sh - List all claude-tower sessions
# Usage: session-list.sh [FORMAT] | [--long] [--state STATE]
#   FORMAT: raw (default), pretty, json

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-list.sh"

# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

# Options (the long form for scripts and the non-interactive `:` Claude):
#   --long        one line per session, tab-separated:
#                 id  state  name  title  dir  transcript
#                 (name = the registry name, "" when none; title = the
#                 first prompt; dir and transcript "" when unknown)
#   --state S     only sessions in state S; without --long, prints the ids
#                 one per line, ready to hand to `tower restore`
# A bare FORMAT word (raw, pretty, json) keeps the old behaviour.
format=""
long=0
want_state=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --long | -l) long=1 ;;
        --state)
            [[ $# -ge 2 ]] || {
                handle_error "--state needs a state"
                exit 2
            }
            want_state="$2"
            shift
            ;;
        --state=*) want_state="${1#--state=}" ;;
        *) format="$1" ;;
    esac
    shift
done

if [[ -n "$want_state" ]]; then
    case "$want_state" in
        busy | active | starting | dormant | external | dead | lost) ;;
        *)
            handle_error "Unknown state: $want_state (expected busy, active, starting, dormant, external, dead or lost)"
            exit 2
            ;;
    esac
fi

# One --long line. Every field is single-line: a tab or newline inside a
# name or title would split it, so both become a space.
_long_line() {
    local session_id="$1" state="$2" claude_id name="" title="" dir="" jsonl=""
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    claude_id=$(live_claude_id "$session_id")
    load_metadata "$session_id" 2>/dev/null && name="$META_SESSION_NAME"
    title=$(get_session_title "$claude_id" 2>/dev/null) || title=""
    if jsonl=$(find_session_jsonl "$claude_id" 2>/dev/null); then
        dir=$(get_session_cwd "$jsonl" 2>/dev/null) || dir=""
    else
        jsonl=""
    fi
    [[ -z "$dir" ]] && dir="${META_LAUNCH_DIR:-}"
    name="${name//[$'\t\n']/ }"
    title="${title//[$'\t\n']/ }"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$session_id" "$state" "$name" "$title" "$dir" "$jsonl"
}

if ((long)) || [[ -n "$want_state" ]]; then
    # Follow /clear'd sessions to the conversation their pane runs now, as
    # the Navigator does; without the map live_claude_id falls back to the
    # live_id the Navigator last recorded, stale when it is not running.
    # Called bare, not in $(...): it sets globals.
    build_live_id_map
    while IFS=':' read -r session_id state; do
        [[ -z "$session_id" ]] && continue
        [[ -n "$want_state" && "$state" != "$want_state" ]] && continue
        if ((long)); then
            _long_line "$session_id" "$state"
        else
            printf '%s\n' "$session_id"
        fi
    done < <(list_all_sessions)
    exit 0
fi

format="${format:-raw}"

case "$format" in
    raw | --raw)
        list_all_sessions
        ;;
    pretty | --pretty)
        while IFS=':' read -r session_id state; do
            [[ -z "$session_id" ]] && continue

            state_icon=$(get_state_icon "$state")
            display_name="${session_id#tower_}"

            printf "%s %-25s\n" "$state_icon" "$display_name"
        done < <(list_all_sessions)
        ;;
    json | --json)
        echo "["
        first=true
        while IFS=':' read -r session_id state; do
            [[ -z "$session_id" ]] && continue
            [[ "$first" == "true" ]] && first=false || echo ","
            cat <<EOF
  {
    "session_id": "$session_id",
    "state": "$state"
  }
EOF
        done < <(list_all_sessions)
        echo "]"
        ;;
    *)
        handle_error "Unknown format: $format"
        exit 1
        ;;
esac
