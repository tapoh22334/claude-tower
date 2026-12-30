#!/usr/bin/env bash
# session-restore.sh - Restore a dormant session
# Usage: session-restore.sh [session_id...]
#   With ids: restore each one; a failure is reported and the rest still run,
#   and the exit is 1 when any failed. Without: pick from a menu.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-restore.sh"

# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

if [[ $# -gt 0 ]]; then
    # Several ids: type claude into each in the background, as Navigator's r
    # does (#138). Each waits up to ~6 s for its shell, so a long serial run
    # outlasts the 120 s Bash timeout of the `:` Claude that called it, and
    # the session in flight is left as a bare shell.
    [[ $# -gt 1 ]] && export TOWER_START_DETACH=1
    failed=0
    for arg in "$@"; do
        # Validate and ensure session_id has tower_ prefix (security: prevent injection)
        if ! session_id=$(ensure_tower_prefix "$arg"); then
            handle_error "Invalid session ID format: $arg"
            failed=1
            continue
        fi
        session_open_begin "$session_id"
        # Already running is the goal reached, not a failure: a retry after a
        # partial run must not turn the whole call red.
        if session_tmux has-session -t "$session_id" 2>/dev/null; then
            handle_info "Already active: ${session_id#tower_}"
            continue
        fi
        restore_session "$session_id" || failed=1
    done
    exit "$failed"
else
    # Interactive: select from dormant sessions
    dormant_sessions=()

    for meta_file in "${TOWER_METADATA_DIR}"/*.meta; do
        [[ -f "$meta_file" ]] || continue
        sid=$(basename "$meta_file" .meta)
        state=$(get_session_state "$sid")
        if [[ "$state" == "$STATE_DORMANT" ]]; then
            dormant_sessions+=("${sid#tower_}")
        fi
    done

    if [[ ${#dormant_sessions[@]} -eq 0 ]]; then
        handle_info "No dormant sessions to restore"
        exit 0
    fi

    # Build tmux display-menu dynamically
    menu_items=()
    idx=1
    for sid in "${dormant_sessions[@]}"; do
        # Menu format: "label" "key" "command"
        menu_items+=("$sid" "$idx" "run-shell '$SCRIPT_DIR/session-restore.sh tower_$sid'")
        ((idx++)) || true
    done

    # Show menu
    if [[ ${#menu_items[@]} -gt 0 ]]; then
        tmux display-menu -T "Restore Dormant Session" "${menu_items[@]}" 2>/dev/null
    else
        echo "Dormant sessions:"
        printf '%s\n' "${dormant_sessions[@]}"
    fi
fi
