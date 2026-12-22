#!/usr/bin/env bash
# group-deliver.sh - Hand a group's waiting notices to its conductor (#239).
# Usage: group-deliver.sh <gid>     (started by group_notices_start)
#
# Runs until nothing waits, for 12 hours after the last notice at most; the next session that is
# done, or restoring the conductor, starts another. One per group: a second
# one leaves at once. See lib/group-notices.sh for what it waits for.
#   CLAUDE_TOWER_NOTICE_INTERVAL  seconds between tries (default 10)
#   CLAUDE_TOWER_NOTICE_MAX       seconds to keep trying (default 43200)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="group-deliver.sh"
# It may outlive its caller by hours: hold neither its directory nor its files.
cd / || exit 1
for ((fd = 3; fd < 64; fd++)); do eval "exec $fd>&-"; done
source "$SCRIPT_DIR/../lib/common.sh"
set +e
trap - ERR
# Nobody watches this process: its errors go to the log, not to a client.
export TOWER_QUIET_ERRORS=1

gid="${1:-}"
[[ "$gid" =~ ^g_[0-9a-f]{8}$ ]] || exit 2
interval="${CLAUDE_TOWER_NOTICE_INTERVAL:-10}"
max="${CLAUDE_TOWER_NOTICE_MAX:-43200}"
_group_notices_file "$gid"

exec 8>"${TOWER_METADATA_DIR}/${gid}.deliver.lock"
SECONDS=0
waiting=""
while flock -n 8; do
    while :; do
        now=$(cat "$GROUP_NOTICES_FILE" 2>/dev/null)
        if [[ "$now" != "$waiting" ]]; then SECONDS=0; fi
        waiting="$now"
        group_notices_deliver "$gid" 8>&-
        rc=$?
        ((rc == 1)) || break
        ((SECONDS < max)) || exit 0
        # The first tries come quickly: often only the conductor's input has
        # to be redrawn.
        if ((SECONDS < 10 && interval > 3)); then sleep 3 8>&-; else sleep "$interval" 8>&-; fi
    done
    flock -u 8
    # A notice written after the last look and before the unlock started a
    # deliverer that found the lock taken; it is this one's to deliver. So is
    # what waited for a conductor who was named in that moment.
    [[ -s "$GROUP_NOTICES_FILE" ]] || break
    if ((rc == 2)); then
        groups_load
        [[ -n "${TOWER_GROUP_CONDUCTOR[$gid]:-}" ]] || break
    fi
done
exit 0
