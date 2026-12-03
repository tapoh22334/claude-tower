#!/usr/bin/env bash
# session-list.sh - List all claude-tower sessions
# Usage: session-list.sh [FORMAT] | [--long | --json] [--state STATE]
#   FORMAT: raw (default), pretty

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
#   --json        a JSON array, one object per session (#157), for programs
#                 such as the MCP server: id, state, wait, name, title, dir,
#                 transcript, last_activity. wait is what a live session is
#                 waiting on (input, permission, question; "" when working or
#                 not running); last_activity is the transcript's newest
#                 write in epoch seconds, 0 when unknown.
#   --state S     only sessions in state S; without --long or --json, prints
#                 the ids one per line, ready to hand to `tower restore`
# A bare FORMAT word (raw, pretty) keeps the old behaviour; `json` is the
# same as --json.
format=""
long=0
json=0
want_state=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --long | -l) long=1 ;;
        --json | json) json=1 ;;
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

if ((long && json)); then
    handle_error "--long and --json cannot be combined"
    exit 2
fi

# A JSON string literal. Backslash and quote escaped, tab/newline/CR spelled
# out, any other control character dropped: names and titles come from what
# people typed, and one stray byte must not make the whole array unparseable.
_json_str() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//[$'\x01'-$'\x1f']/}"
    printf '"%s"' "$s"
}

# One --json object, on one line.
_json_line() {
    local session_id="$1" state="$2" claude_id name="" title="" dir="" jsonl="" wait="" activity=0
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    claude_id=$(live_claude_id "$session_id")
    load_metadata "$session_id" 2>/dev/null && name="$META_SESSION_NAME"
    title=$(get_session_title "$claude_id" 2>/dev/null) || title=""
    if jsonl=$(find_session_jsonl "$claude_id" 2>/dev/null); then
        dir=$(get_session_cwd "$jsonl" 2>/dev/null) || dir=""
        activity=$(get_session_activity "$jsonl" 2>/dev/null) || activity=0
    else
        jsonl=""
    fi
    [[ -z "$dir" ]] && dir="${META_LAUNCH_DIR:-}"
    [[ "$activity" =~ ^[0-9]+$ ]] || activity=0
    case "$state" in
        busy | active | starting | external)
            wait=$(get_wait_state "$session_id" 2>/dev/null) || wait=""
            ;;
    esac
    printf '{"id":%s,"state":%s,"wait":%s,"name":%s,"title":%s,"dir":%s,"transcript":%s,"last_activity":%s}' \
        "$(_json_str "$session_id")" "$(_json_str "$state")" "$(_json_str "$wait")" \
        "$(_json_str "$name")" "$(_json_str "$title")" "$(_json_str "$dir")" \
        "$(_json_str "$jsonl")" "$activity"
}

if ((long || json)) || [[ -n "$want_state" ]]; then
    # Follow /clear'd sessions to the conversation their pane runs now, as
    # the Navigator does; without the map live_claude_id falls back to the
    # live_id the Navigator last recorded, stale when it is not running.
    # Called bare, not in $(...): it sets globals.
    build_live_id_map
    ((json)) && echo "["
    first=1
    while IFS=':' read -r session_id state; do
        [[ -z "$session_id" ]] && continue
        [[ -n "$want_state" && "$state" != "$want_state" ]] && continue
        if ((json)); then
            ((first)) || echo ","
            first=0
            _json_line "$session_id" "$state"
        elif ((long)); then
            _long_line "$session_id" "$state"
        else
            printf '%s\n' "$session_id"
        fi
    done < <(list_all_sessions)
    if ((json)); then
        ((first)) || echo
        echo "]"
    fi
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
    *)
        handle_error "Unknown format: $format"
        exit 1
        ;;
esac
