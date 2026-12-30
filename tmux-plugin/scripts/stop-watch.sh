#!/usr/bin/env bash
# stop-watch.sh - Stop done sessions once nothing is lost by it (#271).
# Usage: stop-watch.sh     (started by stop_done_watch)
#
# Looks at the sessions queued in rest/ until none is left. One at a time: a
# second one leaves at once. See lib/stop-done.sh for what keeps a session.
#
# Every round is a new process under the same pid (exec): it can run for
# days, and an updated Tower must not be watched over by the old code.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="stop-watch.sh"
# It outlives its caller: hold neither its directory nor its files. 8 is the
# lock, kept from round to round.
cd / || exit 1
for ((fd = 3; fd < 64; fd++)); do ((fd == 8)) || eval "exec $fd>&-"; done
[[ "${1:-}" == --again ]] || exec 8>&-
source "$SCRIPT_DIR/../lib/common.sh"
set +e
trap - ERR
# Nobody watches this process: its errors go to the log, not to a client.
export TOWER_QUIET_ERRORS=1

stop_done_enabled || exit 0
interval="${CLAUDE_TOWER_STOP_INTERVAL:-20}"
[[ "$interval" =~ ^[0-9]+$ ]] && ((interval > 0)) || interval=20
queue="$TOWER_METADATA_DIR/rest"
[[ -d "$queue" ]] || exit 0

if [[ "${1:-}" != --again ]]; then
    exec 8>>"$TOWER_METADATA_DIR/locks.stop-watch"
    flock -n 8 || exit 0
fi

shopt -s nullglob
while :; do
    ids=("$queue"/tower_*)
    if ((${#ids[@]} == 0)); then
        flock -u 8
        # Queued after the last look and before the unlock: that watcher
        # found the lock taken and left, so this one goes on.
        ids=("$queue"/tower_*)
        ((${#ids[@]} > 0)) && flock -n 8 || exit 0
        continue
    fi

    # Not reachable is not the same as empty (another tmux, a server that is
    # restarting): the queue stays for the next watcher.
    names=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null 8>&-) || exit 0
    build_live_id_map 8>&-
    for file in "${ids[@]}"; do
        id="${file##*/}"
        # Asked again before it is dropped: the names are as old as the round.
        if ! session_done_current "$id" ||
            { [[ $'\n'"$names"$'\n' != *$'\n'"$id"$'\n'* ]] && ! session_tmux has-session -t "=$id" 2>/dev/null; }; then
            rest_drop "$id"
            continue
        fi
        rest_read "$id" || continue
        # Its transcript was searched for this answer; not every round.
        if [[ "$REST_WHY" == *"scheduled prompt"* ]]; then
            printf -v now '%(%s)T' -1
            at=$(stat -c %Y "$file" 2>/dev/null) || at=0
            ((now - at >= 60)) || continue
            touch "$file" 2>/dev/null
        fi
        session_stop "$id" 8>&- && continue
        case "$STOP_KIND" in
            held | never) rest_write "$id" "$STOP_WHY" ;;
            *) rest_write "$id" "" ;;
        esac
    done
    sleep "$interval" 8>&-
    # Missing for the moment an update replaces it.
    [[ -x "$SCRIPT_DIR/stop-watch.sh" ]] && exec "$SCRIPT_DIR/stop-watch.sh" --again
done
