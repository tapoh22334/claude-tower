#!/usr/bin/env bash
# navigator.sh - Session navigator using socket separation architecture
#
# Architecture:
#   default tmux server    = User's world (Claude Code sessions)
#   -L claude-tower server = Navigator's world (control center)
#
# The Navigator creates a dedicated tmux server (claude-tower) with:
#   - Left pane: Session list with vim-style navigation
#   - Right pane: Real-time view of selected session (connects to default server)
#
# Invocation modes:
#   --direct    Called from detach-client -E (seamless server switching)
#   --open      Open Navigator (legacy popup mode)
#   --close     Close Navigator and return to caller
#   --attach    Full attach to session
#
# Key bindings:
#   j/k    - Navigate sessions
#   Enter  - Full attach to selected session
#   i      - Input mode (focus on right pane)
#   Esc    - Return from input mode to list
#   /, n/N - Search, next/previous match
#   a      - Create new session
#   d      - Delete session
#   R      - Restart Claude in session
#   q      - Quit Navigator

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/common.sh"
source "$SCRIPT_DIR/../lib/error-recovery.sh"

# ============================================================================
# Configuration
# ============================================================================

# Don't trap EXIT in direct mode - let the shell handle it
# trap 'cleanup_nav_state' EXIT INT TERM

# ============================================================================
# Helper Functions
# ============================================================================

# Get first tower session from session server
get_first_tower_session() {
    session_tmux list-sessions -F '#{session_name}' 2>/dev/null | grep '^tower_' | head -1 || echo ""
}

# Count tower sessions on session server
count_tower_sessions() {
    local count
    count=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null | grep -c '^tower_') || true
    echo "${count:-0}"
}

# ============================================================================
# Navigator Setup
# ============================================================================

# The two loops run as the panes' own commands, not typed into a shell. A
# shell survives the loop's death, so the pane never counts as dead, the
# respawn hook never fires, and the person is left looking at a zsh prompt
# (seen 2026-09-26 15:55 after the list loop exited). With the loop as the
# pane command, remain-on-exit keeps the dead pane and its pane id, and the
# pane-died hook from setup_pane_auto_restart runs the same command again.
#
# The view is created first and the list is split in on the left (-b), so
# pane 0.0 is still the list and, more to the point, the list loop starts
# at its final width: its first build bakes the width into the row strings,
# and a build at full window width would wrap for a couple of seconds.
# The hook is installed before that split so the list is covered from its
# first breath.
# Returns 1 when the session could not be created, 2 when the split failed.
_spawn_navigator_panes() {
    TMUX= nav_tmux new-session -d -s "$TOWER_NAV_SESSION" -x "$(_term_cols)" -y "$(_term_lines)" \
        "$(nav_pane_command navigator-view.sh)" || return 1
    setup_pane_auto_restart
    nav_tmux split-window -t "$TOWER_NAV_SESSION" -h -b -l "30%" \
        "$(nav_pane_command navigator-list.sh)" || return 2
    nav_tmux select-pane -t "$TOWER_NAV_SESSION:0.0"
}

# Create Navigator session in dedicated server
create_navigator() {
    debug_log "Creating Navigator session in -L $TOWER_NAV_SOCKET"

    # Ensure state directory exists
    ensure_nav_state_dir

    # Get first session to select
    local first_session
    first_session=$(get_first_tower_session)

    if [[ -n "$first_session" ]]; then
        set_nav_selected "$first_session"
    fi

    _spawn_navigator_panes

    debug_log "Navigator session created"
}

# Attach to Navigator
attach_navigator() {
    info_log "Attaching to Navigator"

    # Check if we have a terminal (required for attach)
    if ! tty -s 2>/dev/null; then
        local err_msg="Cannot attach: no terminal available. Use 'prefix + t, c' from tmux, or run directly in terminal."
        error_log "$err_msg"
        tmux display-message "❌ $err_msg" 2>/dev/null || true
        tmux display-message "📋 Log: $TOWER_LOG_FILE" 2>/dev/null || true
        return 1
    fi

    # Come back to the list, not to whichever pane was active at detach:
    # a session is read only once it is entered with i/Enter (#141), and
    # landing in the view pane would show it without the list knowing.
    nav_tmux select-pane -t "$TOWER_NAV_SESSION:0.0" 2>/dev/null || true

    # Need to unset TMUX to attach to different server
    TMUX= nav_tmux attach-session -t "$TOWER_NAV_SESSION"
}

# Kill Navigator and cleanup
kill_navigator() {
    debug_log "Killing Navigator"

    if is_nav_session_exists; then
        nav_tmux kill-session -t "$TOWER_NAV_SESSION" 2>/dev/null || true
    fi

    cleanup_nav_state
}

# ============================================================================
# Main Entry Points
# ============================================================================

# Open Navigator (main entry point)
open_navigator() {
    info_log "Opening Navigator..."

    # Early check: do we have a terminal?
    if ! tty -s 2>/dev/null; then
        local err_msg="Navigator requires a terminal. Cannot run in background mode."
        error_log "$err_msg"
        tmux display-message "❌ $err_msg" 2>/dev/null || true
        tmux display-message "💡 Try: tmux display-popup -E -w 90% -h 90% '$SCRIPT_DIR/navigator.sh'" 2>/dev/null || true
        return 1
    fi

    # Save caller session for return
    local current_session
    current_session=$(tmux display-message -p '#S' 2>/dev/null || echo "")

    if [[ -n "$current_session" && "$current_session" != "$TOWER_NAV_SESSION" ]]; then
        set_nav_caller "$current_session"
    fi

    # Loops left behind by a vanished terminal keep spinning; opening the
    # Navigator is the moment to clear them out (#30).
    cleanup_orphan_nav_processes

    # Check if Navigator already exists
    if is_nav_session_exists; then
        info_log "Navigator already exists, attaching"
        attach_navigator
    else
        # Open Navigator even with 0 sessions - user can create with 'a'
        info_log "Creating new Navigator"
        create_navigator
        attach_navigator
    fi
}

# Close Navigator and return to caller (detach-client -E version)
# This is called from within Navigator to exit and return to default server
# NOTE: Navigator session is kept alive for fast re-entry
close_navigator() {
    local caller
    caller=$(get_nav_caller)

    info_log "Closing Navigator (keeping session alive), returning to caller: ${caller:-<none>}"

    # Determine target session - check session server first, then fall back to default server
    local target_session=""
    local target_socket=""

    if [[ -n "$caller" ]]; then
        if session_tmux has-session -t "$caller" 2>/dev/null; then
            target_session="$caller"
            target_socket="$TOWER_SESSION_SOCKET"
        elif TMUX= tmux has-session -t "$caller" 2>/dev/null; then
            target_session="$caller"
            target_socket=""  # default server
        fi
    fi

    # Fallback: find any session on session server first, then default server
    if [[ -z "$target_session" ]]; then
        target_session=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || echo "")
        [[ -n "$target_session" ]] && target_socket="$TOWER_SESSION_SOCKET"
    fi
    if [[ -z "$target_session" ]]; then
        target_session=$(TMUX= tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || echo "")
        target_socket=""
    fi

    # DON'T kill Navigator session - keep it for fast re-entry
    # Just clear the caller state (will be set again on next entry)
    # cleanup_nav_state  # Don't clear - keep selected state too

    # Use exec to seamlessly return to appropriate server
    # TMUX= clears the Navigator server context to allow cross-server attach
    if [[ -n "$target_session" ]]; then
        info_log "Detaching and attaching to: $target_session (socket: ${target_socket:-default})"
        if [[ -n "$target_socket" ]]; then
            TMUX= exec tmux -L "$target_socket" attach-session -t "$target_session"
        else
            TMUX= exec tmux attach-session -t "$target_session"
        fi
    else
        info_log "No target session, just exiting"
        exit 0
    fi
}

# Full attach to session (exit Navigator and attach directly)
# Uses exec to seamlessly switch to the target session
# NOTE: Navigator session is kept alive for fast re-entry
full_attach() {
    local session_id="${1:-}"

    if [[ -z "$session_id" ]]; then
        session_id=$(get_nav_selected)
    fi

    if [[ -z "$session_id" ]]; then
        handle_error "No session selected"
        return 1
    fi

    # Validate session ID format (security)
    if ! validate_tower_session_id "$session_id"; then
        handle_error "Invalid session ID format"
        return 1
    fi

    # Check if session exists on session server
    if ! session_tmux has-session -t "$session_id" 2>/dev/null; then
        # Try to restore if dormant
        local state
        state=$(get_session_state "$session_id")

        if [[ "$state" == "$STATE_DORMANT" ]]; then
            info_log "Restoring dormant session: $session_id"
            restore_session "$session_id"
        else
            handle_error "Session does not exist: ${session_id#tower_}"
            return 1
        fi
    fi

    info_log "Full attach to session: $session_id"

    # DON'T kill Navigator session - keep it for fast re-entry
    # The session list and view will continue running in background

    # Use exec to seamlessly attach to the target session on session server
    # TMUX= clears the Navigator server context to allow cross-server attach
    TMUX= exec tmux -L "$TOWER_SESSION_SOCKET" attach-session -t "$session_id"
}

# ============================================================================
# Direct Mode (for detach-client -E)
# ============================================================================

# Direct mode entry point - called from detach-client -E
# This runs AFTER detaching from default server, directly in the user's terminal
# Note: The caller session is written to state file by run-shell BEFORE detach-client -E
#       because detach-client -E does not expand tmux format strings
open_navigator_direct() {
    # Caller session is already written to state file by the keybinding
    # (run-shell expands #{session_name} and writes it before detach-client -E runs)
    local caller_session
    caller_session=$(get_nav_caller)

    info_log "Opening Navigator (direct mode), caller: ${caller_session:-<none>}"

    # Check if Navigator session already exists
    if is_nav_session_exists; then
        info_log "Navigator exists, attaching directly"
        # Just attach - very fast!
        # Note: Can't use nav_tmux function with exec, must use direct command
        # TMUX= clears the environment variable to allow cross-server attach
        # Land on the list, as attach_navigator does (#141).
        nav_tmux select-pane -t "$TOWER_NAV_SESSION:0.0" 2>/dev/null || true
        TMUX= exec tmux -L "$TOWER_NAV_SOCKET" attach-session -t "$TOWER_NAV_SESSION"
    fi

    # Check if there are any sessions to navigate
    local session_count
    session_count=$(count_tower_sessions)

    # Note: We open Navigator even with 0 tower sessions
    # The list will show empty state, and user can create sessions with 'a'
    info_log "Creating new Navigator (session count: $session_count)"

    # Ensure state directory exists
    ensure_nav_state_dir

    # Get first session to select
    local first_session
    first_session=$(get_first_tower_session)
    if [[ -n "$first_session" ]]; then
        set_nav_selected "$first_session"
    fi

    # Create Navigator session with error handling
    # Disable errexit temporarily for session creation
    set +e
    local create_error=""

    local spawn_rc=0
    _spawn_navigator_panes 2>&1 || spawn_rc=$?
    case $spawn_rc in
        0) ;;
        1) create_error="Failed to create Navigator session" ;;
        *) create_error="Failed to split Navigator window" ;;
    esac

    if [[ -n "$create_error" ]]; then
        error_log "$create_error"
        # Try to return to caller session
        local target="${caller_session:-}"
        if [[ -z "$target" ]]; then
            # Try session server first, then default server
            target=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || echo "")
            if [[ -n "$target" ]]; then
                echo "Navigator error: $create_error"
                echo "Returning to session: $target"
                sleep 1
                TMUX= exec tmux -L "$TOWER_SESSION_SOCKET" attach-session -t "$target"
            fi
            target=$(TMUX= tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || echo "")
        fi
        if [[ -n "$target" ]]; then
            echo "Navigator error: $create_error"
            echo "Returning to session: $target"
            sleep 1
            TMUX= exec tmux attach-session -t "$target"
        fi
        exit 1
    fi

    set -e

    info_log "Navigator session created, attaching"

    # Attach to Navigator (this replaces the current process)
    # Note: Can't use nav_tmux function with exec, must use direct command
    # TMUX= clears the environment variable to allow cross-server attach
    TMUX= exec tmux -L "$TOWER_NAV_SOCKET" attach-session -t "$TOWER_NAV_SESSION"
}

# ============================================================================
# Usage
# ============================================================================

usage() {
    cat <<EOF
Usage: $(basename "$0") [command]

Commands:
    (default)       Open Navigator (popup mode, legacy)
    --direct        Open Navigator (direct mode, for detach-client -E)
    --open          Open Navigator (popup mode)
    --close         Close Navigator and return to caller
    --attach <id>   Full attach to session
    --kill          Kill Navigator server

Navigator Architecture:
    Uses socket separation with dedicated tmux server (-L $TOWER_NAV_SOCKET)
    Left pane shows session list, right pane shows live view

Invocation:
    From tmux:     prefix + t  (direct Navigator launch)
    Direct:        ./navigator.sh --direct

Note: Caller session is read from state file (/tmp/claude-tower/caller)
      which is written by tmux run-shell before detach-client -E

Keybindings in Navigator:
    j/k, ↓/↑     Navigate sessions
    g/G          Go to first/last session
    Enter        Full attach to selected session
    i            Focus view pane (input mode)
    Esc          Return to list from input mode
    /, n/N       Search, next/previous match
    a            Create new session
    d            Delete selected session
    r            Restore selected dormant session
    R            Restore all dormant sessions
    ?            Show help
    q            Quit Navigator

EOF
}

# ============================================================================
# Main
# ============================================================================

main() {
    case "${1:-}" in
        --direct)
            # New seamless mode via detach-client -E
            shift
            open_navigator_direct "$@"
            ;;
        --open | "")
            # Legacy popup mode
            open_navigator
            ;;
        --close)
            close_navigator
            ;;
        --attach)
            full_attach "${2:-}"
            ;;
        --kill)
            kill_nav_server
            ;;
        --help | -h)
            usage
            ;;
        *)
            handle_error "Unknown command: $1"
            usage
            exit 1
            ;;
    esac
}

main "$@"
