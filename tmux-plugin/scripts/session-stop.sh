#!/usr/bin/env bash
# session-stop.sh - `tower stop`: end the processes of done sessions and keep
# them listed (#271).
#
#   tower stop <id>... [--dry-run]
#   tower stop --done  [--dry-run]
#
# One line per session on stdout, tab-separated: result, id, name, reason.
#   stopped   its processes have ended (with --dry-run: would-stop)
#   later     not now, for the reason given; Tower stops it once that is gone
#   kept      it stays as it is, for the reason given
# Only the wait for a quiet minute is left out; whatever else keeps a session
# (lib/stop-done.sh) keeps it here too. Exit 1 when an id is not registered or
# not done, 2 for a usage error.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-stop.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    cat >&2 <<'USAGE'
Usage: tower stop <id>... [--dry-run]
       tower stop --done [--dry-run]
USAGE
}

all=0 dry=0 failed=0
ids=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --done) all=1 ;;
        --dry-run) dry=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        -*)
            handle_error "Unknown argument: $1"
            usage
            exit 2
            ;;
        *) ids+=("$1") ;;
    esac
    shift
done
if ((all == (${#ids[@]} > 0))); then
    handle_error "Give session ids, or --done"
    usage
    exit 2
fi

if ! names=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null); then
    # No server and no session are the same to tmux.
    names=""
fi
_runs() { [[ $'\n'"$names"$'\n' == *$'\n'"$1"$'\n'* ]]; }

# Bare calls: they set globals.
build_live_id_map
if ((all)); then
    while IFS= read -r id; do
        if _runs "$id" && session_done_current "$id"; then ids+=("$id"); fi
    done < <(list_all_session_ids)
fi

_name_set() {
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    load_metadata "$1" 2>/dev/null
    NAME="$META_SESSION_NAME"
    if [[ -z "$NAME" ]]; then
        _memo_cid "$1"
        if _memo_title "$MEMO_CID"; then NAME="$MEMO_TITLE"; fi
    fi
    NAME="${NAME//[$'\t\n']/ }"
}

would="" later="" kept=""
for arg in "${ids[@]+"${ids[@]}"}"; do
    if ! id=$(ensure_tower_prefix "$arg"); then
        handle_error "Invalid session id: $arg"
        failed=1
        continue
    fi
    if ! has_metadata "$id"; then
        handle_error "Session not registered: $id"
        failed=1
        continue
    fi
    if ! session_done_current "$id"; then
        handle_error "Session is not done: $id (only done sessions are stopped)"
        failed=1
        continue
    fi
    _name_set "$id"
    STOP_WHY=""
    if ! _runs "$id"; then
        result=kept STOP_WHY="it is not running"
    elif ((dry)); then
        stop_check "$id" now
        case "$STOP_KIND" in
            "") result="would-stop" ;;
            never) result=kept ;;
            *) result=later ;;
        esac
    elif session_stop "$id" now; then
        result=stopped STOP_WHY=""
    elif [[ "$STOP_KIND" == never ]] || ! stop_done_enabled; then
        result=kept
    else
        result=later
        if [[ "$STOP_KIND" == held ]]; then rest_write "$id" "$STOP_WHY"; else rest_write "$id" ""; fi
        stop_done_watch
    fi
    printf -v line '%s\t%s\t%s\t%s\n' "$result" "$id" "$NAME" "$STOP_WHY"
    if ((!dry)); then
        printf '%s' "$line"
        continue
    fi
    case "$result" in
        would-stop) would+="$line" ;;
        later) later+="$line" ;;
        *) kept+="$line" ;;
    esac
done
printf '%s' "$would$later$kept"
exit "$failed"
