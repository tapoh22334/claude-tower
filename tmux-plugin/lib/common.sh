#!/usr/bin/env bash
# Common library for claude-tower
# This file should be sourced by other scripts

# Include guard - prevent multiple sourcing.
#
# Without it a second source dies on "TOWER_DEBUG: readonly variable" and takes
# the caller with it under set -e. That is not hypothetical: any script that
# sources this and then sources another script which also sources it — the
# view scripts do exactly that — crashes on the spot.
[[ -n "${_TOWER_COMMON_LOADED:-}" ]] && return 0
_TOWER_COMMON_LOADED=1

# Strict mode
set -euo pipefail

# ============================================================================
# Error Trap and Debug Mode
# ============================================================================
# Enable debug mode with: export CLAUDE_TOWER_DEBUG=1
readonly TOWER_DEBUG="${CLAUDE_TOWER_DEBUG:-0}"

# Log file path (always available, not just in debug mode)
readonly TOWER_LOG_DIR="${CLAUDE_TOWER_METADATA_DIR:-$HOME/.claude-tower/metadata}"
readonly TOWER_LOG_FILE="${TOWER_LOG_DIR}/tower.log"

# ============================================================================
# Terminal geometry
# ============================================================================
# Every view draws to a fixed-size frame and so has to know the size. Ask tput
# first: it is right whenever it can answer, and tests that stub it keep
# working. It needs a controlling terminal, though — under bats there is none,
# so the answer comes from $TERM or not at all and varies between runs. That
# made rendering tests nondeterministic in a way that reads as flakiness
# rather than failure: tests vanished mid-file instead of reporting a verdict.
# TOWER_TERM_COLS/TOWER_TERM_LINES cover that case; 80x24 is the last resort.
# A stated size wins over a measured one.
#
# These used to ask tput first and fall back to the variable only when it
# could not answer, which made the override useless exactly where it matters:
# on a machine where tput CAN answer, a caller that states its width is
# silently overruled. That is why the header-rule test passed under Docker
# (no tty, so the fallback applied) and failed on the GitHub runner (tty
# present, so the stated 140 was ignored and the runner's own width measured)
# — one commit, green and red at the same time, which reads as flakiness
# rather than the bug it is. Production sets neither variable and still gets
# tput; only a caller that has explicitly stated a size overrides it.
_term_cols() {
    if [[ -n "${TOWER_TERM_COLS:-}" ]]; then
        echo "$TOWER_TERM_COLS"
        return 0
    fi
    local w
    w=$(tput cols 2>/dev/null) && [[ -n "$w" ]] && { echo "$w"; return 0; }
    echo 80
}

_term_lines() {
    if [[ -n "${TOWER_TERM_LINES:-}" ]]; then
        echo "$TOWER_TERM_LINES"
        return 0
    fi
    local h
    h=$(tput lines 2>/dev/null) && [[ -n "$h" ]] && { echo "$h"; return 0; }
    echo 24
}

# Store the calling script name for error messages
TOWER_SCRIPT_NAME="${TOWER_SCRIPT_NAME:-${BASH_SOURCE[1]:-unknown}}"
TOWER_SCRIPT_NAME=$(basename "$TOWER_SCRIPT_NAME")

# Ensure log directory exists
_ensure_log_dir() {
    mkdir -p "$TOWER_LOG_DIR" 2>/dev/null || true
}

# Log to file (always, not just debug mode)
_log_to_file() {
    local level="$1"
    local msg="$2"
    _ensure_log_dir
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$level] [$TOWER_SCRIPT_NAME] $msg" >>"$TOWER_LOG_FILE" 2>/dev/null || true
}

# Error trap handler - called when a command fails
_tower_error_trap() {
    local exit_code=$?
    local line_no="${1:-unknown}"
    local command="${BASH_COMMAND:-unknown}"

    # Don't trigger on intentional exits
    [[ "$exit_code" -eq 0 ]] && return 0

    local error_msg="Line $line_no: Command failed (exit $exit_code): $command"

    # Always log errors to file
    _log_to_file "ERROR" "$error_msg"

    if [[ "$TOWER_DEBUG" == "1" ]]; then
        echo "ERROR: [$TOWER_SCRIPT_NAME] $error_msg" >&2
        echo "DEBUG: Stack trace:" >&2
        local frame=0
        while caller $frame; do
            ((frame++)) || true
        done 2>/dev/null >&2
    fi
}

# Set up error trap
trap '_tower_error_trap ${LINENO}' ERR

# Debug logging function
debug_log() {
    local msg="$1"
    _log_to_file "DEBUG" "$msg"
    [[ "$TOWER_DEBUG" != "1" ]] && return 0
    echo "DEBUG: [$TOWER_SCRIPT_NAME] $msg" >&2
}

# Info logging (always to file, optionally to stderr)
info_log() {
    local msg="$1"
    _log_to_file "INFO" "$msg"
}

# Error logging (always to file and stderr)
error_log() {
    local msg="$1"
    _log_to_file "ERROR" "$msg"
    echo "ERROR: [$TOWER_SCRIPT_NAME] $msg" >&2
}

# ============================================================================
# Colors
# ============================================================================
readonly C_RESET="\033[0m"
readonly C_HEADER="\033[1;36m"  # Cyan bold
readonly C_SESSION="\033[1;34m" # Blue bold
readonly C_WINDOW="\033[0;36m"  # Cyan
readonly C_PANE="\033[0;37m"    # Gray
readonly C_ACTIVE="\033[1;32m"  # Green bold
readonly C_GIT="\033[0;33m"     # Yellow
readonly C_GREEN="\033[0;32m"
readonly C_YELLOW="\033[0;33m"
readonly C_BLUE="\033[0;34m"
readonly C_RED="\033[0;31m"
readonly C_DIFF_ADD="\033[0;32m" # Green
readonly C_DIFF_DEL="\033[0;31m" # Red
readonly C_HUNK="\033[0;36m"     # Cyan
readonly C_INFO="\033[0;33m"     # Yellow

# ============================================================================
# Icons
# ============================================================================
readonly ICON_SESSION="📁"
readonly ICON_WINDOW="🪟"
readonly ICON_PANE="▫"
readonly ICON_ACTIVE="●"
readonly ICON_GIT="⎇"

# ============================================================================
# Configuration
# ============================================================================
readonly TOWER_PROGRAM="${CLAUDE_TOWER_PROGRAM:-claude}"
readonly TOWER_METADATA_DIR="${CLAUDE_TOWER_METADATA_DIR:-$HOME/.claude-tower/metadata}"
readonly PREVIEW_LINES=30

# ============================================================================
# ============================================================================
# Socket Separation Configuration
# ============================================================================
# Claude Tower uses TWO dedicated tmux servers, completely separate from
# the user's default tmux server:
#
#   1. Navigator Server (-L claude-tower): Runs the Navigator UI
#   2. Session Server (-L claude-tower-sessions): Runs Claude Code sessions
#
# This architecture provides:
#   - Complete isolation from user's default tmux environment
#   - Navigator can control sessions without interference
#   - Sessions can be managed independently
#   - Clean separation of concerns

# Navigator server socket (control plane)
readonly TOWER_NAV_SOCKET="${CLAUDE_TOWER_NAV_SOCKET:-claude-tower}"
readonly TOWER_NAV_SESSION="navigator"
readonly TOWER_NAV_WIDTH="${CLAUDE_TOWER_NAV_WIDTH:-24}"

# Session server socket (data plane)
readonly TOWER_SESSION_SOCKET="${CLAUDE_TOWER_SESSION_SOCKET:-claude-tower-sessions}"

# State files for cross-server communication
#
# The directory is overridable for the same reason every other path here is:
# a test (or a second, deliberately isolated Tower) needs somewhere else to
# put it. It used to be a bare literal, which meant tests could only ever
# exercise the one real directory.
readonly TOWER_NAV_STATE_DIR="${CLAUDE_TOWER_NAV_STATE_DIR:-/tmp/claude-tower}"
readonly TOWER_NAV_SELECTED_FILE="${TOWER_NAV_STATE_DIR}/selected"
readonly TOWER_NAV_CALLER_FILE="${TOWER_NAV_STATE_DIR}/caller"
readonly TOWER_NAV_FOCUS_FILE="${TOWER_NAV_STATE_DIR}/focus"
# Which list pane the state files above belong to (see nav_owns_state).
readonly TOWER_NAV_OWNER_FILE="${TOWER_NAV_STATE_DIR}/owner"

# tmux wait-for channel for view pane updates
readonly TOWER_VIEW_UPDATE_CHANNEL="tower-view-update"

# ============================================================================
# Navigator Helper Functions
# ============================================================================

# Validate session ID format (security: prevent command injection)
# Arguments:
#   $1 - Session ID to validate
# Returns:
#   0 if valid tower session ID, 1 if invalid
validate_tower_session_id() {
    local session_id="$1"
    [[ "$session_id" =~ ^tower_[a-zA-Z0-9_-]{1,60}$ ]]
}

# Ensure session ID has tower_ prefix and validate
# Security: Validates input before adding prefix to prevent injection
# Arguments:
#   $1 - Session ID (with or without tower_ prefix)
# Returns:
#   Validated session ID with tower_ prefix, or empty string on failure
# Exit:
#   Returns 1 if validation fails
ensure_tower_prefix() {
    local session_id="$1"

    # Remove tower_ prefix if present for validation
    local name="${session_id#tower_}"

    # Sanitize the name part
    name=$(sanitize_name "$name")

    if [[ -z "$name" ]]; then
        error_log "Invalid session ID: empty after sanitization"
        return 1
    fi

    local result="tower_${name}"

    # Final validation
    if ! validate_tower_session_id "$result"; then
        error_log "Invalid session ID format: $result"
        return 1
    fi

    echo "$result"
}

# Ensure Navigator state directory exists with secure permissions
# Security: Creates directory and sets 700 permissions to prevent access by other users
ensure_nav_state_dir() {
    if [[ ! -d "$TOWER_NAV_STATE_DIR" ]]; then
        mkdir -p "$TOWER_NAV_STATE_DIR" 2>/dev/null || true
    fi
    # Set secure permissions (prevents other users from accessing state files)
    chmod 700 "$TOWER_NAV_STATE_DIR" 2>/dev/null || true
}

# Check if Navigator server is running
is_nav_server_running() {
    tmux -L "$TOWER_NAV_SOCKET" list-sessions &>/dev/null
}

# Check if Navigator session exists
is_nav_session_exists() {
    tmux -L "$TOWER_NAV_SOCKET" has-session -t "$TOWER_NAV_SESSION" 2>/dev/null
}

# Run command on Navigator server
#
# The call that starts this server gives it the caller's environment, which in
# a profile session holds the resolved key (#264).
nav_tmux() {
    if [[ -z "${CLAUDE_TOWER_PROFILE+x}${CLAUDE_TOWER_PROFILE_VARS+x}" ]]; then
        tmux -L "$TOWER_NAV_SOCKET" "$@"
        return
    fi
    (
        # shellcheck disable=SC2086  # a list of names profile-exec.sh made
        unset ${CLAUDE_TOWER_PROFILE_VARS:-} CLAUDE_TOWER_PROFILE CLAUDE_TOWER_PROFILE_VARS
        tmux -L "$TOWER_NAV_SOCKET" "$@"
    )
}

# Execute tmux command on SESSION server (for Claude Code sessions)
# This isolates all Claude sessions from the user's default tmux server
#
# The tmux call that finds no server starts one, and that server keeps the
# caller's environment as its global environment for every pane it ever
# makes. Called from inside a Claude Code session, that environment says
# "SDK child session" (CLAUDECODE, CLAUDE_CODE_ENTRYPOINT=sdk-cli, ...), and
# every claude Tower started afterwards withheld the Artifact tool (#165).
# So Claude's own session variables never reach the tmux process.
# Tower's control variables (_TOWER_CONTROL_VARS) are kept out the same way
# (#167).
session_tmux() {
    local -a leaked=("${!CLAUDE_CODE_@}")
    local v
    for v in CLAUDECODE CLAUDE_PID CLAUDE_EFFORT "${_TOWER_CONTROL_VARS[@]}"; do
        [[ -n "${!v+x}" ]] && leaked+=("$v")
    done
    if [[ -n "${CLAUDECODE+x}" ]]; then
        for v in "${_CLAUDE_BASH_TOOL_VARS[@]}"; do
            [[ -n "${!v+x}" ]] && leaked+=("$v")
        done
    fi
    # A profile's variables describe the session that set them (#012): a
    # claude started from inside a profile session must not inherit them.
    [[ -n "${CLAUDE_TOWER_PROFILE+x}" ]] && leaked+=("CLAUDE_TOWER_PROFILE")
    [[ -n "${CLAUDE_TOWER_PROFILE_VARS+x}" ]] && leaked+=("CLAUDE_TOWER_PROFILE_VARS")
    for v in ${CLAUDE_TOWER_PROFILE_VARS:-}; do
        [[ -n "${!v+x}" ]] && leaked+=("$v")
    done
    if ((${#leaked[@]} == 0)); then
        TMUX= tmux -L "$TOWER_SESSION_SOCKET" "$@"
        return
    fi
    # No exec: bash execs the last command of a subshell by itself, and an
    # explicit exec would skip a tmux() function a test defines.
    (
        unset "${leaked[@]}"
        TMUX= tmux -L "$TOWER_SESSION_SOCKET" "$@"
    )
}

# Is $1 a variable Claude Code sets for the session it runs in? These describe
# that one session (its id, entrypoint, socket) and are wrong in any other.
# CLAUDE_TOWER_* and the user's own settings (CLAUDE_CONFIG_DIR, ANTHROPIC_*)
# are not among them. Keep in step with the list in session_tmux.
_is_claude_session_var() {
    case "$1" in
        CLAUDECODE | CLAUDE_CODE_* | CLAUDE_PID | CLAUDE_EFFORT) return 0 ;;
    esac
    return 1
}

# Variables Claude Code's Bash tool sets for the commands it runs. Under these
# names a user may have values of their own (GIT_EDITOR above all), so they
# are dropped only where CLAUDECODE shows they came from Claude. Left in a
# pane, GIT_EDITOR=true makes `git commit` skip the editor.
_CLAUDE_BASH_TOOL_VARS=(AI_AGENT GIT_EDITOR COREPACK_ENABLE_AUTO_PIN NoDefaultCurrentDirectoryInExePath)

# Variables Tower sets to instruct one child script (start detached, which
# pane is the Navigator, stay quiet, the terminal size, ...). Each one is an
# instruction for that call only. Left in the session server's global
# environment, it reached every pane, so `tower` and the test suite run inside
# a session started detached without being asked (#167). The user's own
# settings under the TOWER_ prefix (TOWER_FINDER, TOWER_PROJECTS_DIR, ...)
# are not among them. The last two (#242) are true of one caller and of one
# pane: who is asking, and which session this is.
_TOWER_CONTROL_VARS=(TOWER_START_DETACH TOWER_NAV_PANE TOWER_QUIET_ERRORS
    TOWER_ADD_DEFAULT_DIR TOWER_TERM_COLS TOWER_TERM_LINES TOWER_TTY
    CLAUDE_TOWER_SENDER CLAUDE_TOWER_SESSION_ID)

_is_tower_control_var() {
    local v
    for v in "${_TOWER_CONTROL_VARS[@]}"; do
        [[ "$1" == "$v" ]] && return 0
    done
    return 1
}

_is_claude_bash_tool_var() {
    local v
    for v in "${_CLAUDE_BASH_TOOL_VARS[@]}"; do
        [[ "$1" == "$v" ]] && return 0
    done
    return 1
}

# A server started before #165 / #167 were fixed may still hold Claude's or
# Tower's control variables in its global environment; remove them so the
# next pane starts clean. A profile's variables go only by the list the server
# itself holds: by the caller's list, a value the user set under the same name
# would be deleted for every later session (#264).
_scrub_session_server_env() {
    local line name from_claude="" profile_vars=" CLAUDE_TOWER_PROFILE CLAUDE_TOWER_PROFILE_VARS "
    local -a names=()
    while IFS= read -r line; do
        [[ "$line" == -* ]] && continue
        names+=("${line%%=*}")
        [[ "${line%%=*}" == CLAUDECODE ]] && from_claude=1
        [[ "${line%%=*}" == CLAUDE_TOWER_PROFILE_VARS ]] && profile_vars+="${line#*=} "
    done < <(session_tmux show-environment -g 2>/dev/null)
    for name in "${names[@]}"; do
        if _is_claude_session_var "$name" || _is_tower_control_var "$name" ||
            [[ "$profile_vars" == *" $name "* ]] ||
            { [[ -n "$from_claude" ]] && _is_claude_bash_tool_var "$name"; }; then
            session_tmux set-environment -g -u "$name" 2>/dev/null || true
        fi
    done
    return 0
}

# Get currently selected session from state file
get_nav_selected() {
    if [[ -f "$TOWER_NAV_SELECTED_FILE" ]]; then
        cat "$TOWER_NAV_SELECTED_FILE" 2>/dev/null || echo ""
    fi
}

# Set currently selected session.
#
# Refuses to write if this process is not the Navigator's current list pane.
# `q` only detaches the client (quit_navigator), and the pane-exited hook
# respawns navigator-list.sh, so a list loop can outlive the Navigator that
# owned it. Two of them then shared this one file: the survivor kept writing
# its own cursor into it while the visible Navigator drew the highlight from
# its own in-memory array. The highlight and the file disagreed, and `D`
# reads the file — so the confirmation prompt named the row under the cursor
# while session-delete.sh was handed the stale id and killed a different
# session. Deleting the wrong session is not recoverable, so the writer is
# gated rather than the reader.
set_nav_selected() {
    local session_id="$1"
    nav_owns_state || return 0
    _nav_state_dir_ready
    echo "$session_id" >"$TOWER_NAV_SELECTED_FILE"
}

# ensure_nav_state_dir once per process, not once per write. j/k writes the
# selection on every key, and ensure_nav_state_dir forks chmod each time: a
# few ms per key on a loaded machine, which is what made held j/k fall behind
# (#205). The directory is still checked with the -d builtin on every call, so
# one removed under us is made again with the right permissions.
_NAV_STATE_DIR_READY=""
_nav_state_dir_ready() {
    [[ -n "$_NAV_STATE_DIR_READY" && -d "$TOWER_NAV_STATE_DIR" ]] && return 0
    ensure_nav_state_dir
    _NAV_STATE_DIR_READY=1
}

# ----------------------------------------------------------------------------
# Moving the cursor: the view shows a card, not the session (#205)
#
# While j/k is held the list does not redirect the view pane on every row.
# Switching the view's nested client makes the session server repaint each
# session passed over, on the same CPU the list needs to draw its cursor. The
# list records when the cursor last moved; the view draws a light card for
# the selected row while the cursor is moving and attaches only once it has
# rested for NAV_MOVE_SETTLE_US. A card, not the old session left on screen:
# the right pane then always names the row the cursor is on.
#
# EPOCHREALTIME is bash 5. Under bash 4 nothing is recorded, so the view never
# thinks the cursor is moving and the list redirects the view as before.
# ----------------------------------------------------------------------------
readonly NAV_MOVE_SETTLE_US=150000

# Microseconds now, in NAV_NOW_US; returns 1 without EPOCHREALTIME. The
# separator follows LC_NUMERIC (a comma in some locales), so every non-digit
# is dropped rather than only a dot.
NAV_NOW_US=0
_nav_now_us() {
    [[ -n "${EPOCHREALTIME:-}" ]] || return 1
    NAV_NOW_US="${EPOCHREALTIME//[!0-9]/}"
}

# Record that the cursor moved now. $1 overrides the time (0 = at rest).
nav_mark_moved() {
    local t="${1-}"
    if [[ -z "$t" ]]; then
        _nav_now_us || return 0
        t=$NAV_NOW_US
    fi
    nav_owns_state || return 0
    _nav_state_dir_ready
    printf '%s\n' "$t" >"$TOWER_NAV_STATE_DIR/view_moved_at" 2>/dev/null || true
}

# True while the cursor moved less than NAV_MOVE_SETTLE_US ago.
view_selection_moving() {
    local t="" f="$TOWER_NAV_STATE_DIR/view_moved_at"
    [[ -r "$f" ]] || return 1
    read -r t <"$f" 2>/dev/null || return 1
    [[ "$t" =~ ^[0-9]+$ ]] && ((t > 0)) || return 1
    _nav_now_us || return 1
    # EPOCHREALTIME is the wall clock. If it steps back, a moved-at time
    # in the future counts as at rest rather than holding the card until
    # the clock catches up.
    ((NAV_NOW_US >= t && NAV_NOW_US - t < NAV_MOVE_SETTLE_US))
}

# Detach the view's nested client, so its loop stops showing the session and
# draws the moving card instead. Nothing to do when it shows a card already.
nav_detach_view() {
    local view_tty
    view_tty=$(nav_tmux display-message -t "$TOWER_NAV_SESSION:0.1" -p '#{pane_tty}' 2>/dev/null)
    [[ -n "$view_tty" ]] || return 0
    session_tmux detach-client -t "$view_tty" 2>/dev/null || true
}

# Rows of the list that are not sessions: a project (dir:<path>, or
# dir@<gid>:<path> in the group view) and a group's heading (grp:<gid>).
nav_id_is_session() { [[ "$1" != dir:* && "$1" != dir@* && "$1" != grp:* ]]; }

# After the cursor has rested: make sure the view's client, if it is attached,
# is on the selected session. The view attaches by itself once the cursor
# rests, but a burst that starts while that attach is still connecting finds
# no client to detach, and the attach then lands on the row the cursor has
# already left. Only a client on the wrong session is switched, so the usual
# case costs no repaint.
nav_settle_view() {
    local selected view_tty line tty sess
    selected=$(get_nav_selected)
    [[ -n "$selected" ]] && nav_id_is_session "$selected" || return 0
    view_tty=$(nav_tmux display-message -t "$TOWER_NAV_SESSION:0.1" -p '#{pane_tty}' 2>/dev/null)
    [[ -n "$view_tty" ]] || return 0
    while IFS=' ' read -r tty sess; do
        [[ "$tty" == "$view_tty" ]] || continue
        [[ "$sess" == "$selected" ]] && return 0
        nav_redirect_view
        return 0
    done < <(session_tmux list-clients -F '#{client_tty} #{client_session}' 2>/dev/null)
    # No client: the view shows a card, or an attach is still connecting.
    return 1
}

# Point the Navigator's view pane at the currently selected session.
#
# The view pane's nested client sits inside `attach-session`, so it cannot
# notice a change to the selection file by itself; whoever moves the
# selection has to redirect that client. List mode does this on every j/k,
# and any other mode that moves the selection (the queue) must do the same,
# or the highlight and the right-hand pane show different sessions and the
# next Enter types into the wrong one.
#
# Live session: switch the nested client straight onto it (one step, which
# also unblocks navigator-view.sh's attach so its poll resumes there). Not
# live (dormant / unregistered): switch-client would fail and leave the old
# pane on screen, so detach the client instead; the view's poll then paints
# the dormant/placeholder screen for the new selection.
# A done session (#186) is browsed as its summary: while the list has the
# focus, the view pane draws the done card instead of attaching. i/Enter
# moves the focus to the view, and the view then attaches as usual.
# The view pane counts as in use when it is the Navigator's active pane, not
# only when the focus file says so: a click or a tmux pane key moves into it
# without i/Enter, and a focus file left at "view" by a list loop that
# restarted would otherwise attach every done row. The focus file decides
# only when tmux cannot be asked.
view_shows_done_card() {
    is_session_done "$1" || return 1
    local active
    if active=$(nav_tmux display-message -p -t "$TOWER_NAV_SESSION:0.1" '#{pane_active}' 2>/dev/null) &&
        [[ "$active" == [01] ]]; then
        [[ "$active" == 0 ]]
        return
    fi
    [[ "$(get_nav_focus)" != view ]]
}

nav_redirect_view() {
    local selected view_tty
    selected=$(get_nav_selected)
    [[ -z "$selected" ]] && return 0

    view_tty=$(nav_tmux display-message -t "$TOWER_NAV_SESSION:0.1" -p '#{pane_tty}' 2>/dev/null)
    [[ -z "$view_tty" ]] && return 0

    # While the `:` history shows a run (lib/quick-cmd.sh), the view pane leaves
    # the session and draws that run instead: detach its nested client.
    local qpid _qrun
    if [[ -s "$TOWER_NAV_STATE_DIR/quick_cmd_view" ]] &&
        read -r qpid _qrun <"$TOWER_NAV_STATE_DIR/quick_cmd_view" &&
        [[ "$qpid" =~ ^[0-9]+$ ]] && kill -0 "$qpid" 2>/dev/null; then
        session_tmux detach-client -t "$view_tty" 2>/dev/null || true
        return 0
    fi

    # A project row or a group's heading is never a session. Decide by the id's
    # shape, not by has-session: tmux resolves "dir:" as session "dir" by
    # prefix, so a session named dir* would have been switched to.
    # A done session shows its summary card, drawn by the view's own poll
    # once the client is detached.
    if nav_id_is_session "$selected" && ! view_shows_done_card "$selected" &&
        session_tmux has-session -t "$selected" 2>/dev/null; then
        session_tmux switch-client -c "$view_tty" -t "$selected" 2>/dev/null || true
    else
        session_tmux detach-client -t "$view_tty" 2>/dev/null || true
    fi
    return 0
}

# ----------------------------------------------------------------------------
# Handing the user back from a full-screen view (Tile)
#
# A view runs as a window inside a real tower_* session, and the person is
# attached to that session. The way back must not be `tmux attach-session`
# run from inside the view's pane: that spawns a client inside the session it
# attaches to, the Navigator comes up nested, and opening a view again from
# there attaches the session to itself — each level one status line smaller
# (#37). Instead, detach the OUTER client with -E so the next attach runs in
# the person's terminal, outside every pane; the view script then exits and
# its window closes.
# ----------------------------------------------------------------------------

# The tty of the client the person is looking through. Among the clients of
# the session this pane lives in, skip any whose tty is a pane on the
# Navigator server — that is the view pane's own nested client, and
# detaching it would strand the Navigator's right-hand pane. Most recent
# activity wins among the rest (they just pressed the key). Fails if none.
_view_outer_client_tty() {
    local session nav_ttys tty _rest
    session=$(session_tmux display-message -p '#{session_name}' 2>/dev/null) || return 1
    [[ -n "$session" ]] || return 1
    nav_ttys=$(nav_tmux list-panes -a -F '#{pane_tty}' 2>/dev/null || true)
    while read -r tty _rest; do
        [[ -n "$tty" ]] || continue
        if [[ -n "$nav_ttys" ]] && grep -qxF -- "$tty" <<<"$nav_ttys"; then
            continue
        fi
        echo "$tty"
        return 0
    done < <(session_tmux list-clients -t "$session" -F '#{client_tty} #{client_activity}' 2>/dev/null | sort -k2,2nr)
    return 1
}

# Detach the outer client and run $1 in its place. No client found: nothing
# to hand over — the caller exits and the window closes; the person, if they
# are attached at all, is left on the session's other window.
_view_handoff() {
    local cmd="$1" tty
    tty=$(_view_outer_client_tty) || return 1
    session_tmux detach-client -t "$tty" -E "$cmd" 2>/dev/null || return 1
}

view_return_to_navigator() {
    _view_handoff "TMUX= tmux -L $(printf '%q' "$TOWER_NAV_SOCKET") attach-session -t $(printf '%q' "$TOWER_NAV_SESSION")" || true
    return 0
}

# ----------------------------------------------------------------------------
# Sweeping Navigator processes that lost their terminal (#30)
#
# q only detaches, the pane-exited hook respawns, and a tmux server going
# away leaves list/view loops running with no pane behind them. They spin
# until their own EOF guard fires — one burned 40% CPU for eight days. When
# the Navigator opens, any Tower script of ours whose tty is not a pane on
# either Tower server is nobody's, and is asked to stop.
# ----------------------------------------------------------------------------

# The command a Navigator pane runs: the script, with stderr appended to a
# log next to tower.log. A pane's stderr dies with the pane, so when the list
# loop exited with status 1 four times in a day, the one line that said why
# was gone every time (#62). The scripts' own stderr is otherwise silent.
# $1 = script basename, $2 = scripts dir (default: this Tower's).
# %q, not single quotes: the respawn hook wraps this in `run-shell '…'`, and
# a literal ' in the command closes tmux's own quote — a path with a space
# then fails set-hook outright. %q's backslash form survives every layer
# (tmux single quote → sh "…" → $SHELL -c) and is valid in the pane's zsh too.
nav_pane_command() {
    local script="$1" dir="${2:-${SCRIPT_DIR:-}}"
    printf '%q 2>>%q' "$dir/$script" "$TOWER_LOG_DIR/${script%.sh}.stderr.log"
}

# Signal traps for the long-running Navigator loops. A trap that only
# restores the terminal and returns lets the loop CONTINUE after SIGTERM
# (bash resumes after the handler; read comes back with rc>128, which the
# key reader files as a timeout) — so the sweep below could not stop the very
# loops it was written for. Restore on EXIT, and make HUP/INT/TERM exit.
#
# Every exit is logged with the script's name and how it ended. The Navigator
# has vanished without a word four times; the view logged its cleanup, the
# list logged nothing, and nothing said whether a signal came from outside or
# the tmux server went away underneath. A line per exit is what makes the
# next one attributable. $2 names the script in that line.
_NAV_TRAP_NAME=""
nav_install_signal_traps() {
    local restore="${1:-:}"
    _NAV_TRAP_NAME="${2:-${TOWER_SCRIPT_NAME:-navigator}}"
    # The restore snippet is a literal handed in by the caller, so it is
    # expanded now on purpose; everything else is read when the trap fires.
    # shellcheck disable=SC2064
    trap '_nav_log_exit "$_NAV_TRAP_NAME" $? "$BASH_COMMAND" "${BASH_SOURCE[0]:-}"; '"$restore" EXIT
    trap '_nav_log_signal "$_NAV_TRAP_NAME" HUP; exit 129' HUP
    trap '_nav_log_signal "$_NAV_TRAP_NAME" INT; exit 130' INT
    trap '_nav_log_signal "$_NAV_TRAP_NAME" TERM; exit 143' TERM
}

_nav_log_exit() {
    # $1 name, $2 exit status, $3 the command that was running when the shell
    # exited, $4 the file it came from. For a fatal error (an unbound
    # variable under set -u, a failed eval) bash's message goes to the pane's
    # stderr (now kept in <script>.stderr.log); the command that was
    # executing is what the trap itself can still see. ($LINENO inside an
    # EXIT trap is always 1, so it is not recorded.)
    local where="${4:-}"
    where="${where##*/}"
    _log_to_file "INFO" "$1: loop exit (status ${2:-?}, pid $$) last command: ${3:-?} in ${where:-?}"
}

_nav_log_signal() {
    # $1 name, $2 signal. Log the parent as it is NOW (bash's $PPID is fixed
    # at startup and does not follow a re-parent): after the tmux server dies
    # the current parent is init/a subreaper, so "parent 1" alongside SIGHUP
    # reads as "server gone", while a live parent means someone sent it.
    local parent="$PPID"
    if [[ -r /proc/$$/stat ]]; then
        parent=$(awk '{print $4}' /proc/$$/stat 2>/dev/null || echo "$PPID")
    fi
    _log_to_file "INFO" "$1: received SIG$2 (pid $$, parent now $parent, at start $PPID)"
}

# Value of environment variable $2 in process $1, from /proc. Empty when
# unset; fails when the process's environment cannot be read (not Linux, not
# ours, gone) — callers treat that as "do not touch".
_proc_env() {
    local pid="$1" name="$2" line
    [[ -r "/proc/$pid/environ" ]] || return 1
    while IFS= read -r -d '' line; do
        if [[ "$line" == "$name="* ]]; then
            printf '%s\n' "${line#*=}"
            return 0
        fi
    done <"/proc/$pid/environ"
    printf '\n'
    return 0
}

# Does process $1 belong to THIS Tower (same socket pair)? A second Tower on
# overridden sockets has its own panes on servers we do not list, and its
# loops must not read as orphans to us. Unreadable environment: not ours.
_proc_is_this_tower() {
    local pid="$1" nav sess
    nav=$(_proc_env "$pid" CLAUDE_TOWER_NAV_SOCKET) || return 1
    sess=$(_proc_env "$pid" CLAUDE_TOWER_SESSION_SOCKET) || return 1
    [[ "$nav" == "${CLAUDE_TOWER_NAV_SOCKET:-}" && "$sess" == "${CLAUDE_TOWER_SESSION_SOCKET:-}" ]]
}

# Pure: given "pid tty args" lines and the live pane ttys ("/dev/pts/N", one
# per line), print the pids of Navigator pane loops (list/view, run by a
# shell) that are not on a live pane. Only those two: tile/tail have a CLI
# entry point (`tower tile`) that legitimately runs outside any Tower pane,
# and they stop on their own when their terminal goes. An empty live list
# prints nothing: a server we cannot see is not a licence to kill.
_orphan_nav_pids() {
    local procs="$1" live="$2"
    [[ -n "$live" ]] || return 0
    local pid tty args
    while read -r pid tty args; do
        [[ -n "$pid" ]] || continue
        # An interpreter running the script — not an editor or pager that
        # merely has the path as an argument.
        [[ "$args" =~ ^([^\ ]*/)?(ba)?sh(\ -[A-Za-z]+)*\ .*tmux-plugin/scripts/(navigator-list|navigator-view)\.sh(\ |$) ]] || continue
        [[ "$pid" == "$$" ]] && continue
        if [[ "$tty" == "?" || -z "$tty" ]]; then
            echo "$pid"
            continue
        fi
        grep -qxF -- "/dev/$tty" <<<"$live" || echo "$pid"
    done <<<"$procs"
}

cleanup_orphan_nav_processes() {
    local procs live_nav live_sess pid
    # Both servers must answer: a half view of the panes would mark the
    # other half's loops as orphans.
    live_nav=$(nav_tmux list-panes -a -F '#{pane_tty}' 2>/dev/null) || return 0
    live_sess=$(session_tmux list-panes -a -F '#{pane_tty}' 2>/dev/null) || return 0
    procs=$(ps -U "$(id -u)" -o pid=,tty=,args= 2>/dev/null || true)
    while read -r pid; do
        [[ -n "$pid" ]] || continue
        _proc_is_this_tower "$pid" || continue
        info_log "Sweeping orphaned Navigator process $pid (no pane behind it)"
        kill -TERM "$pid" 2>/dev/null || true
    done < <(_orphan_nav_pids "$procs" "$live_nav"$'\n'"$live_sess")
    return 0
}

# True if this process is the Navigator list pane that currently owns the
# shared state files.
#
# The owner is recorded as a pane id rather than a PID: respawn-pane reuses
# the pane and replaces the process, so a PID would go stale on every
# auto-restart while the pane legitimately stays the owner.
#
# Anything that is not a list pane (session-add.sh, tile.sh, the CLI) has no
# TOWER_NAV_PANE at all and is left free to write — those callers are
# one-shot and are not the racing party.
nav_owns_state() {
    [[ -z "${TOWER_NAV_PANE:-}" ]] && return 0

    # read, not $(cat): this runs on every j/k (#205).
    local owner=""
    [[ -f "$TOWER_NAV_OWNER_FILE" ]] && { read -r owner <"$TOWER_NAV_OWNER_FILE" 2>/dev/null || true; }

    # Unclaimed: the first list pane to ask takes it.
    if [[ -z "$owner" ]]; then
        claim_nav_state
        return 0
    fi

    [[ "$owner" == "$TOWER_NAV_PANE" ]]
}

# Record this process's pane as the owner of the shared state files.
claim_nav_state() {
    [[ -z "${TOWER_NAV_PANE:-}" ]] && return 0
    ensure_nav_state_dir
    echo "$TOWER_NAV_PANE" >"$TOWER_NAV_OWNER_FILE"
}

# Get caller session (session to return to on quit)
get_nav_caller() {
    if [[ -f "$TOWER_NAV_CALLER_FILE" ]]; then
        cat "$TOWER_NAV_CALLER_FILE" 2>/dev/null || echo ""
    fi
}

# Set caller session
set_nav_caller() {
    local session_id="$1"
    ensure_nav_state_dir
    echo "$session_id" >"$TOWER_NAV_CALLER_FILE"
}

# Get current focus (list or view)
get_nav_focus() {
    if [[ -f "$TOWER_NAV_FOCUS_FILE" ]]; then
        cat "$TOWER_NAV_FOCUS_FILE" 2>/dev/null || echo "list"
    else
        echo "list"
    fi
}

# get_nav_focus into NAV_FOCUS, without the $(...) fork: render_list asks
# for it on every frame (#205).
NAV_FOCUS="list"
nav_focus_into() {
    NAV_FOCUS="list"
    [[ -f "$TOWER_NAV_FOCUS_FILE" ]] || return 0
    read -r NAV_FOCUS <"$TOWER_NAV_FOCUS_FILE" 2>/dev/null || true
    [[ -n "$NAV_FOCUS" ]] || NAV_FOCUS="list"
}

# Set current focus
#
# Gated like set_nav_selected: a list loop that outlived its Navigator would
# otherwise keep flipping focus for the Navigator now on screen.
set_nav_focus() {
    local focus="$1" # "list" or "view"
    nav_owns_state || return 0
    _nav_state_dir_ready
    echo "$focus" >"$TOWER_NAV_FOCUS_FILE"
}

# Clean up Navigator state files
cleanup_nav_state() {
    rm -f "$TOWER_NAV_SELECTED_FILE" "$TOWER_NAV_CALLER_FILE" "$TOWER_NAV_FOCUS_FILE" \
        "$TOWER_NAV_OWNER_FILE" 2>/dev/null || true
}

# Kill Navigator server
kill_nav_server() {
    if is_nav_server_running; then
        nav_tmux kill-server 2>/dev/null || true
    fi
    cleanup_nav_state
}

# ============================================================================
# Input Sanitization
# ============================================================================
# These functions handle user input security:
# - sanitize_name: Removes dangerous characters (prevents command injection)
# - validate_path_within: Prevents path traversal attacks (e.g., ../../etc/passwd)
# - normalize_session_name: Converts user input to internal session_id format
#
# Processing flow: user_input → sanitize_name → normalize_session_name → session_id

# Sanitize session/branch name to prevent path traversal and command injection
# Security: Removes all characters except alphanumeric, hyphen, and underscore
#           to prevent shell injection and path traversal attacks
# Arguments:
#   $1 - Input string to sanitize (user_input)
# Returns:
#   Sanitized string (empty if input is entirely invalid)
sanitize_name() {
    local input="$1"
    # Remove any characters that aren't alphanumeric, hyphen, or underscore
    # Also collapse multiple underscores/hyphens and trim leading/trailing ones
    echo "$input" | tr -cd '[:alnum:]_-' | sed 's/^[-_]*//;s/[-_]*$//' | head -c 64
}

# Validate that a path is within the expected directory (prevent path traversal)
# Security: Prevents directory traversal attacks by ensuring resolved path
#           stays within the allowed base directory
# Arguments:
#   $1 - Path to validate
#   $2 - Expected base directory
# Returns:
#   0 if valid, 1 if invalid (path escapes base directory)
validate_path_within() {
    local path="$1"
    local base="$2"

    # Validate inputs
    [[ -z "$path" || -z "$base" ]] && return 1

    # Normalize paths (handle .., ., and make absolute)
    # Use Python as fallback for macOS which lacks realpath -m
    local resolved_path resolved_base

    # Try GNU realpath -m first (Linux), fall back to manual normalization (macOS)
    if resolved_path=$(realpath -m "$path" 2>/dev/null); then
        resolved_base=$(realpath -m "$base" 2>/dev/null) || return 1
    else
        # macOS fallback: manually normalize path
        # Remove trailing slashes and normalize
        resolved_base="${base%/}"
        # For the path, ensure it's absolute and normalize
        if [[ "$path" == /* ]]; then
            resolved_path="$path"
        else
            resolved_path="$(pwd)/$path"
        fi
        # Remove .. and . components manually
        # Simple check: ensure path doesn't contain .. that could escape
        if [[ "$path" == *".."* ]]; then
            return 1
        fi
        resolved_path="${resolved_path%/}"
    fi

    # Check if path is base itself, or a path under base (require a "/"
    # boundary so a sibling directory that merely shares base's characters
    # as a string prefix, e.g. "/foobar" vs base "/foo", isn't misclassified
    # as being within base).
    [[ "$resolved_path" == "$resolved_base" || "$resolved_path" == "$resolved_base"/* ]]
}

# Normalize session name to create session_id
# Converts sanitized user input to internal tmux session identifier format
# Arguments:
#   $1 - Sanitized session name
# Returns:
#   Session ID with tower_ prefix (e.g., "tower_my-project")
normalize_session_name() {
    local name="$1"
    echo "tower_${name}" | tr ' .' '_'
}

# ============================================================================
# Error Handling
# ============================================================================

# Display error message to user via tmux and stderr
# Arguments:
#   $1 - Error message
#   $2 - (optional) Exit code to return (default: does not exit)
handle_error() {
    local msg="$1"
    local exit_code="${2:-}"
    local formatted_msg="${C_RED}Error:${C_RESET} $msg"

    # Always log to file
    _log_to_file "ERROR" "$msg"

    echo -e "$formatted_msg" >&2

    # Skip tmux display-message if TOWER_QUIET_ERRORS is set
    # (Navigator UI handles error display itself)
    if [[ -z "${TOWER_QUIET_ERRORS:-}" ]]; then
        tmux display-message "❌ Error: $msg" 2>/dev/null || true
    fi

    if [[ -n "$exit_code" ]]; then
        exit "$exit_code"
    fi
}

# Display warning message to user via tmux
# Arguments:
#   $1 - Warning message
handle_warning() {
    local msg="$1"
    local formatted_msg="${C_YELLOW}Warning:${C_RESET} $msg"

    _log_to_file "WARN" "$msg"

    echo -e "$formatted_msg" >&2
    tmux display-message "⚠️ Warning: $msg" 2>/dev/null || true
}

# Display info message to user via tmux
# Arguments:
#   $1 - Info message
handle_info() {
    local msg="$1"
    _log_to_file "INFO" "$msg"
    tmux display-message "$msg" 2>/dev/null || true
}

# Display success message
# Arguments:
#   $1 - Success message
handle_success() {
    local msg="$1"
    local formatted_msg="${C_GREEN}Success:${C_RESET} $msg"

    _log_to_file "INFO" "Success: $msg"

    echo -e "$formatted_msg"
    tmux display-message "✓ $msg" 2>/dev/null || true
}

# Graceful error exit with cleanup hint
# Arguments:
#   $1 - Error message
#   $2 - Exit code (default: 1)
die() {
    local msg="$1"
    local exit_code="${2:-1}"

    handle_error "$msg"

    if [[ "$TOWER_DEBUG" == "1" ]]; then
        echo "DEBUG: Exiting with code $exit_code from ${FUNCNAME[1]:-main}" >&2
    fi

    exit "$exit_code"
}

# ============================================================================
# Dependency Checks
# ============================================================================

# Installation hints for common missing dependencies
declare -A INSTALL_HINTS=(
    [fzf]="Install fzf: https://github.com/junegunn/fzf#installation"
    [git]="Install git: apt install git / brew install git"
    [tmux]="Install tmux: apt install tmux / brew install tmux"
    [claude]="Install Claude Code: https://docs.anthropic.com/en/docs/claude-code"
    [realpath]="Install coreutils: apt install coreutils / brew install coreutils"
)

# Check if required command is available
# Arguments:
#   $1 - Command name
# Returns:
#   0 if available, 1 if not
require_command() {
    local cmd="$1"
    if ! command -v "$cmd" &>/dev/null; then
        local hint="${INSTALL_HINTS[$cmd]:-}"
        local msg="'$cmd' is required but not installed"
        [[ -n "$hint" ]] && msg="$msg. $hint"
        handle_error "$msg"
        return 1
    fi
    debug_log "Dependency check passed: $cmd"
    return 0
}

# Check all required dependencies at once
# Returns:
#   0 if all available, 1 if any missing
require_all_dependencies() {
    local missing=()

    for cmd in git tmux; do
        if ! command -v "$cmd" &>/dev/null; then
            missing+=("$cmd")
        fi
    done

    if [[ ${#missing[@]} -gt 0 ]]; then
        handle_error "Missing required dependencies: ${missing[*]}"
        for cmd in "${missing[@]}"; do
            local hint="${INSTALL_HINTS[$cmd]:-}"
            [[ -n "$hint" ]] && echo "  - $hint" >&2
        done
        return 1
    fi

    return 0
}

# ============================================================================
# Confirmation Dialog
# ============================================================================

# Show confirmation dialog using tmux display-menu
# Arguments:
#   $1 - Message to display
# Returns:
#   0 if confirmed (Yes), 1 if declined (No) or error
confirm() {
    local msg="$1"
    local result_file
    result_file=$(mktemp)

    # Use tmux display-menu for confirmation
    tmux display-menu -T "$msg" \
        "Yes" y "run-shell 'echo yes > $result_file'" \
        "No" n "run-shell 'echo no > $result_file'" \
        2>/dev/null

    # Wait briefly for menu result
    sleep 0.2

    local result
    result=$(cat "$result_file" 2>/dev/null || echo "no")
    rm -f "$result_file"

    [[ "$result" == "yes" ]]
}

# ============================================================================
# Metadata Management
# ============================================================================
# Metadata is stored as simple key=value files for each session.
# This allows recovery of session info even if tmux session options are lost.

# Ensure metadata directory exists with secure permissions
ensure_metadata_dir() {
    if [[ ! -d "$TOWER_METADATA_DIR" ]]; then
        mkdir -p "$TOWER_METADATA_DIR" 2>/dev/null || true
        chmod 700 "$TOWER_METADATA_DIR" 2>/dev/null || true
    fi
}

# Save session metadata (minimal registry: which sessions Tower manages).
# All session facts (cwd, activity) are derived from Claude's transcripts.
#
# launch_dir is the one exception, and it is a hint rather than a fact: the
# transcript stays authoritative, but it does not exist for the first seconds
# after `claude --session-id` is sent. Without something to fall back on the
# Navigator files a brand-new row under the unknown group and then moves it,
# which is jarring at exactly the moment the user is watching for it.
# Arguments:
#   $1 - Session ID (with tower_ prefix)
#   $2 - Optional display name
#   $3 - Optional directory the session was started in
save_metadata() {
    local session_id="$1"
    local session_name="${2:-}"
    local launch_dir="${3:-}"

    ensure_metadata_dir

    local metadata_file="${TOWER_METADATA_DIR}/${session_id}.meta" is_new=""
    [[ -f "$metadata_file" ]] || is_new=1

    {
        if [[ -n "$session_name" ]]; then
            echo "session_name=${session_name}"
        fi
        if [[ -n "$launch_dir" ]]; then
            echo "launch_dir=${launch_dir}"
        fi
        echo "created_at=$(date -Iseconds)"
    } >"$metadata_file"
    if [[ -n "$is_new" ]]; then session_event created "$session_id"; fi
}

# Load session metadata from file
# Sets: META_SESSION_NAME, META_CREATED_AT, META_LAUNCH_DIR. Unknown keys
# (old format) ignored; a file written before launch_dir existed simply leaves
# META_LAUNCH_DIR empty.
load_metadata() {
    local session_id="$1"
    local metadata_file="${TOWER_METADATA_DIR}/${session_id}.meta"

    META_SESSION_NAME=""
    META_CREATED_AT=""
    META_LAUNCH_DIR=""
    META_LIVE_ID=""

    if [[ -f "$metadata_file" ]]; then
        while IFS='=' read -r key value; do
            case "$key" in
                session_name) META_SESSION_NAME="$value" ;;
                created_at) META_CREATED_AT="$value" ;;
                launch_dir) META_LAUNCH_DIR="$value" ;;
                live_id) META_LIVE_ID="$value" ;;
            esac
        done <"$metadata_file"
        return 0
    fi
    return 1
}

# Record the Claude session id last seen live in Tower session $1 (see
# live_claude_id). Rewrites only the live_id= line, leaving created_at alone
# — save_metadata stamps a fresh created_at, which would make the session
# look "starting" again. Old readers ignore the key (Principle IV).
record_live_id() {
    local session_id="$1" live_id="$2"
    local metadata_file="${TOWER_METADATA_DIR}/${session_id}.meta"
    [[ -f "$metadata_file" ]] || return 0
    [[ "$live_id" =~ ^[0-9a-fA-F-]{36}$ ]] || return 0
    local current
    # Read here, not with grep | cut: the list build gets here for every
    # pane whose conversation is not its launch id, on every rebuild.
    local _l
    current=""
    while IFS= read -r _l || [[ -n "$_l" ]]; do
        if [[ "$_l" == live_id=* ]]; then
            current="${_l#live_id=}"
            break
        fi
    done <"$metadata_file" 2>/dev/null || true
    [[ "$current" == "$live_id" ]] && return 0
    # Another registered session's conversation is never this one's (#176):
    # recorded, the next restore here would resume it a second time, and two
    # claude processes would write one transcript.
    # Refused once in this process: the Navigator rebuilds every few
    # seconds, and a refusal stands until the pane changes conversation.
    # A string, not an associative array: this file is also sourced inside
    # functions (tests), where declare -A would make it local.
    [[ $'\n'"$_LIVE_ID_REFUSED" == *$'\n'"$session_id"$'\t'"$live_id"$'\n'* ]] && return 0
    local owner
    owner=$(_live_id_owner "$live_id" "$session_id")
    if [[ -n "$owner" ]]; then
        _LIVE_ID_REFUSED+="$session_id"$'\t'"$live_id"$'\n'
        _log_to_file "WARN" "live_id not recorded: $session_id pane runs $live_id, which is $owner's conversation (${3:-})"
        return 0
    fi
    _log_to_file "INFO" "live_id $session_id: ${current:-${session_id#tower_}} -> $live_id (${3:-})"
    local tmp="${metadata_file}.$$"
    { grep -v '^live_id=' "$metadata_file"; echo "live_id=${live_id}"; } >"$tmp" 2>/dev/null &&
        mv -f "$tmp" "$metadata_file"
    rm -f "$tmp" 2>/dev/null
    return 0
}

# The registered session, other than $2, whose conversation $1 is: the one
# launched with that id, or the one whose live_id it is. Empty when none.
# One grep over the registry, not one per file.
_LIVE_ID_REFUSED=""
_live_id_owner() {
    local live_id="$1" self="$2" hits f
    if [[ "tower_$live_id" != "$self" && -f "${TOWER_METADATA_DIR}/tower_${live_id}.meta" ]]; then
        printf '%s\n' "tower_$live_id"
        return 0
    fi
    hits=$(grep -lxF "live_id=$live_id" "$TOWER_METADATA_DIR"/tower_*.meta 2>/dev/null) || hits=""
    while IFS= read -r f; do
        [[ -n "$f" ]] || continue
        f="${f##*/}"
        f="${f%.meta}"
        [[ "$f" == "$self" ]] && continue
        printf '%s\n' "$f"
        return 0
    done <<<"$hits"
    return 0
}

# New-session mark (#151). A session Tower created carries a <id>.new file
# next to its metadata until the person opens it once (i/Enter); the
# Navigator shows it as ✚ meanwhile. Kept out of the .meta file on purpose:
# the background rebuild rewrites that file (record_live_id), and a second
# read-modify-write from the key loop could lose either update. Kept out of
# /tmp so a reboot does not forget which sessions were never looked at. A
# session without the file (an adopted conversation, any session from before
# #151) is not new. Marked only when the session is registered.
mark_session_new() {
    [[ -f "${TOWER_METADATA_DIR}/${1}.meta" ]] || return 0
    : >"${TOWER_METADATA_DIR}/${1}.new" 2>/dev/null || true
}

# No fork: the list build calls this once per row.
is_session_new() {
    [[ -f "${TOWER_METADATA_DIR}/${1}.new" ]]
}

clear_session_new() {
    rm -f "${TOWER_METADATA_DIR}/${1}.new" 2>/dev/null || true
}

# Done mark (#186). A session that finished its work carries <id>.done next
# to its metadata. It stays until the owner has read the summary and removed
# the session, or until new work reaches it: tower send takes it off, and so
# does a prompt typed into the session after the mark (session_done_refresh).
# Not a state: the session keeps running and keeps its state; the Navigator
# shows ✔ in place of the state icon. Kept out of the .meta file and out of
# /tmp for the reasons mark_session_new gives. Its mtime is when it was
# marked. Layout:
#   transcript=<path of the conversation when marked>   (absent: unknown)
#   offset=<its size in bytes then>
#   ---
#   <the summary: purpose, what was done, result>
# Written with tmp+mv so a rebuild never reads half a summary. Fails for an
# unregistered session.
#   $1 session id   $2 summary   $3 (optional) the session's transcript
mark_session_done() {
    local session_id="$1" summary="$2" jsonl="${3:-}" size
    local file="${TOWER_METADATA_DIR}/${session_id}.done"
    [[ -f "${TOWER_METADATA_DIR}/${session_id}.meta" ]] || return 1
    local tmp="${file}.$$"
    if {
        if [[ -n "$jsonl" && -f "$jsonl" ]] && size=$(stat -c %s "$jsonl" 2>/dev/null); then
            printf 'transcript=%s\noffset=%s\n' "$jsonl" "$size"
        fi
        printf -- '---\n%s\n' "$summary"
    } >"$tmp" 2>/dev/null && mv -f "$tmp" "$file"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

# No fork: the list build calls this once per row.
is_session_done() {
    [[ -f "${TOWER_METADATA_DIR}/${1}.done" ]]
}

# The summary alone (everything after the --- line).
session_done_summary() {
    local file="${TOWER_METADATA_DIR}/${1}.done" line out="" body=0
    [[ -f "$file" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        if ((body)); then
            out+="$line"$'\n'
        elif [[ "$line" == --- ]]; then
            body=1
        fi
    done <"$file"
    printf '%s' "$out"
}

# Epoch seconds the session was marked done, 0 when it is not.
session_done_at() {
    local file="${TOWER_METADATA_DIR}/${1}.done" at
    at=$(stat -c %Y "$file" 2>/dev/null) || at=0
    echo "${at:-0}"
}

# session_done_refresh with the session's transcript looked up, then whether
# it is (still) done. For callers that hold no transcript path.
session_done_current() {
    is_session_done "$1" || return 1
    local jsonl
    _memo_cid "$1"
    _memo_jsonl "$MEMO_CID" || true
    jsonl="$MEMO_JSONL"
    session_done_refresh "$1" "$jsonl"
    is_session_done "$1"
}

# Several readers can notice the new work at once; the one whose rename
# succeeds took the mark off and records it.
clear_session_done() {
    local file="${TOWER_METADATA_DIR}/${1}.done"
    [[ -f "$file" ]] || return 0
    if mv "$file" "$file.$BASHPID" 2>/dev/null; then
        rm -f "$file.$BASHPID" 2>/dev/null || true
        session_event undone "$1"
    fi
}

# Whether prompt text $1 only asks the session to close (#232): /safe-close,
# with or without arguments. Closing a done session is not new work, so it
# keeps the done mark. A full-auto session runs safe-close by itself and
# marks itself done; the owner sending /safe-close as well used to take the
# mark off, and the second safe-close, finding nothing left to do, did not
# mark it again. session_done_refresh skips the same prompt in a transcript.
# Text with a space before the slash is not a command to Claude Code, and the
# transcript check would count it as a prompt, so it does not count here
# either.
prompt_closes_session() {
    [[ "$1" == /safe-close || "$1" == "/safe-close"[[:space:]]* ]]
}

# Take the done mark off when the person has given the session new work since
# it was marked: a prompt in the transcript after the recorded offset, or a
# different conversation in its pane (/clear). Typing into the session in the
# Navigator's view is the common way back to work, and it goes through no
# Tower command. Only prompts count: Claude's own report after `tower done`,
# tool results, meta entries and harness notifications do not (the same
# rules as the MCP server's _is_prompt), and neither does /safe-close
# (prompt_closes_session): typed as a command, Claude Code writes it as
# <command-message>safe-close…, and its skill text as a meta entry. A mark
# without a recorded transcript is left alone.
#   $1 session id   $2 the session's transcript now ("" when unknown)
session_done_refresh() {
    local session_id="$1" now="${2:-}" file key value marked="" offset="" size
    file="${TOWER_METADATA_DIR}/${session_id}.done"
    [[ -f "$file" ]] || return 0
    while IFS='=' read -r key value; do
        case "$key" in
            transcript) marked="$value" ;;
            offset) offset="$value" ;;
            ---) break ;;
        esac
    done <"$file"
    [[ -n "$marked" && "$offset" =~ ^[0-9]+$ && -n "$now" ]] || return 0
    if [[ "$now" != "$marked" ]]; then
        clear_session_done "$session_id"
        return 0
    fi
    size=$(stat -c %s "$now" 2>/dev/null) || return 0
    ((size > offset)) || return 0
    if tail -c +"$((offset + 1))" "$now" 2>/dev/null |
        grep -F '"type":"user"' |
        grep -v -e '"isMeta":true' -e '"isCompactSummary":true' -e '"tool_use_id"' \
            -e '"content":"<task-notification' -e '"content":"<system-reminder' \
            -e '"text":"<task-notification' -e '"text":"<system-reminder' \
            -e '"content":"<command-message>safe-close</command-message>' \
            -e '"content":"/safe-close"' -e '"content":"/safe-close ' >/dev/null; then
        clear_session_done "$session_id"
    fi
    return 0
}

# Delete session metadata file
# Arguments:
#   $1 - Session ID
delete_metadata() {
    local session_id="$1"
    local metadata_file="${TOWER_METADATA_DIR}/${session_id}.meta"

    group_forget_session "$session_id" || true
    if [[ -f "$metadata_file" ]]; then
        rm -f "$metadata_file"
    fi
    # The initial prompt `tower open` saved for the session (see
    # start_claude_session) has no reader once the session is gone.
    rm -f "${TOWER_METADATA_DIR}/${session_id}.prompt" 2>/dev/null || true
    # The session's profile goes with it (REQ-012-014).
    profile_clear "$session_id"
    profile_move_clear "$session_id"
    # Nor the new-session mark (#151), nor the done mark (#186): it goes with
    # the session, which is not the same as taking it off. Nor what the hooks
    # and a sender left for it (#242).
    clear_session_new "$session_id"
    rm -f "${TOWER_METADATA_DIR}/${session_id}.done" 2>/dev/null || true
    hook_state_clear "$session_id"
    session_sender_clear "$session_id"
    stop_done_forget "$session_id"
}

# ----------------------------------------------------------------------------
# Project registry (value/002-project-rows)
#
# The Navigator's groups used to be derived from sessions alone, so a project
# vanished from the list with its last session. The registry remembers the
# directories a session was ever started in; a group with zero sessions stays
# listed as a header row. One canonical absolute path per line. Written with
# tmp+mv like the metadata files, so a rebuild never reads a half file.
# ----------------------------------------------------------------------------
TOWER_PROJECTS_FILE="${TOWER_METADATA_DIR}/projects.list"

# Canonical form of a directory path: absolute, symlinks resolved when it
# exists, no trailing slash. Prints nothing and fails for a relative path.
canon_project_dir() {
    local d="${1:-}"
    d="${d/#\~/$HOME}"
    [[ "$d" == /* ]] || return 1
    if [[ -d "$d" ]]; then
        d=$(cd -- "$d" 2>/dev/null && pwd -P) || return 1
    fi
    d="${d%/}"
    [[ -z "$d" ]] && d="/"
    echo "$d"
}

# A linked git worktree belongs to its repository's project (#154): sessions
# in ../repo-feature are listed under repo, not as a project of their own.
# Answers are cached per directory in this file, so a rebuild does not run
# git once per row: "dir<TAB>root<TAB>signature" lines, the last one for a
# dir wins. The signature is what the dir's .git looked like when git was
# asked (_git_link_sig); a new answer is written only when it has changed.
TOWER_WORKTREE_ROOTS_FILE="${TOWER_METADATA_DIR}/worktree-roots.cache"

# What $1/.git is: "f:<its gitdir line>" for a file (a worktree or a
# submodule), "d" for a directory (a main tree), "-" for nothing.
_git_link_sig() {
    local line=""
    if [[ -f "$1/.git" ]]; then
        IFS= read -r line <"$1/.git" || true
        printf 'f:%s\n' "$line"
    elif [[ -d "$1/.git" ]]; then
        echo d
    else
        echo -
    fi
}

# The project dir a directory belongs to: for a linked worktree (or a
# directory inside one) the main working tree, else the directory itself,
# canonical. A directory that is gone keeps the last answer seen for it, so
# a removed worktree's sessions stay with their repository; one never seen
# is returned as it is.
project_root_dir() {
    local d root="" sig="" line rest cur
    _memo_canon "${1:-}" || {
        printf '%s\n' "${1:-}"
        return 0
    }
    d="$MEMO_CANON"
    if [[ -f "$TOWER_WORKTREE_ROOTS_FILE" ]]; then
        while IFS= read -r line; do
            [[ "${line%%$'\t'*}" == "$d" ]] || continue
            rest="${line#*$'\t'}"
            root="${rest%%$'\t'*}"
            sig="${rest#*$'\t'}"
        done <"$TOWER_WORKTREE_ROOTS_FILE"
    fi
    if [[ ! -d "$d" ]]; then
        printf '%s\n' "${root:-$d}"
        return 0
    fi
    cur=$(_git_link_sig "$d")
    if [[ -n "$root" && "$sig" == "$cur" ]]; then
        printf '%s\n' "$root"
        return 0
    fi
    root=$(_worktree_main_dir "$d") || root="$d"
    ensure_metadata_dir
    printf '%s\t%s\t%s\n' "$d" "$root" "$cur" >>"$TOWER_WORKTREE_ROOTS_FILE" 2>/dev/null || true
    printf '%s\n' "$root"
}

# Main-tree counterpart of $1 (an existing canonical dir) when it is in a
# linked worktree; fails otherwise (not a repo, the main tree, a bare repo).
_worktree_main_dir() {
    local d="$1" out git_dir common prefix main
    out=$(git -C "$d" rev-parse --git-dir --git-common-dir --show-prefix 2>/dev/null) || return 1
    {
        IFS= read -r git_dir
        IFS= read -r common
        IFS= read -r prefix
    } <<<"$out"
    [[ "$git_dir" == /* ]] || git_dir="$d/$git_dir"
    [[ "$common" == /* ]] || common="$d/$common"
    git_dir=$(cd -- "$git_dir" 2>/dev/null && pwd -P) || return 1
    common=$(cd -- "$common" 2>/dev/null && pwd -P) || return 1
    [[ "$git_dir" != "$common" ]] || return 1
    # The main tree is the parent of its .git; a bare repository has none.
    [[ "${common##*/}" == ".git" ]] || return 1
    main="${common%/.git}"
    [[ -z "$main" ]] && main="/"
    prefix="${prefix%/}"
    # A subdirectory keeps its place under the main tree, unless the main
    # tree has no such directory (it exists only on the worktree's branch):
    # then the main tree itself, rather than a group for a missing dir.
    if [[ -n "$prefix" && -d "${main%/}/$prefix" ]]; then
        main="${main%/}/$prefix"
    fi
    printf '%s\n' "$main"
}

# Registered project directories, one per line, in file order. Blank and
# relative lines are skipped (a hand-edited file must not take the list down).
list_projects() {
    [[ -f "$TOWER_PROJECTS_FILE" ]] || return 0
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == /* ]] || continue
        echo "$line"
    done <"$TOWER_PROJECTS_FILE"
}

project_registered() {
    local want line
    want=$(canon_project_dir "$1") || return 1
    while IFS= read -r line; do
        _registry_line_is "$line" "$want" && return 0
    done < <(list_projects)
    return 1
}

# 0 if registry line $1 stands for canonical dir $2: the same path, or a
# worktree path that resolves to the same project. Lines written before
# #154 can hold a worktree path; the list shows them as the main project,
# so removing that project must take them too.
_registry_line_is() {
    [[ "$1" == "$2" ]] && return 0
    [[ "$(project_root_dir "$1")" == "$(project_root_dir "$2")" ]]
}

# Run "$@" holding the registry lock, when flock exists. Two session starts
# at once (tower open A / tower open B) would otherwise both read the same
# list and the later mv would drop the other's entry.
_with_projects_lock() {
    if command -v flock >/dev/null 2>&1; then
        (
            flock -w 5 9 || exit 1
            "$@"
        ) 9>"${TOWER_PROJECTS_FILE}.lock"
    else
        "$@"
    fi
}

_register_project_locked() {
    local d="$1" tmp
    project_registered "$d" && return 0
    tmp=$(mktemp "${TOWER_PROJECTS_FILE}.XXXXXX") || return 1
    if { list_projects; echo "$d"; } >"$tmp" 2>/dev/null && mv -f "$tmp" "$TOWER_PROJECTS_FILE"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

_unregister_project_locked() {
    local d="$1" tmp
    project_registered "$d" || return 1
    tmp=$(mktemp "${TOWER_PROJECTS_FILE}.XXXXXX") || return 1
    local line ok=1
    while IFS= read -r line; do
        _registry_line_is "$line" "$d" && continue
        printf '%s\n' "$line" >>"$tmp" || ok=0
    done < <(list_projects)
    if ((ok)); then
        if mv -f "$tmp" "$TOWER_PROJECTS_FILE"; then
            return 0
        fi
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

# register_project DIR — add DIR (canonical) unless present. Not an error to
# register twice; callers register on every session start.
register_project() {
    local d
    d=$(canon_project_dir "$1") || return 1
    # Never a worktree path: the list groups it under its repository (#154).
    d=$(project_root_dir "$d")
    ensure_metadata_dir
    _with_projects_lock _register_project_locked "$d"
}

# unregister_project DIR — remove DIR. Fails (1) when it was not registered.
unregister_project() {
    local d
    d=$(canon_project_dir "$1") || return 1
    # The project a worktree path is listed under is its repository (#154).
    d=$(project_root_dir "$d")
    _with_projects_lock _unregister_project_locked "$d"
}

# Working dir of a registered session ("" when unknown): the transcript's cwd
# is the authority, with the launch_dir recorded at registration as the
# fallback for the first seconds before a transcript exists. nav-build's
# _session_cwd is this (it wraps it so the META_* globals stay local there).
#
# After /clear the live id has no transcript (or an empty one) until the
# first prompt, and a registration older than launch_dir has nothing else to
# offer, so the row fell into the unknown group (#90). /clear never moves the
# session to another project: the launch id's transcript still says where it is.
# Only for that gap — once the live transcript has a cwd it wins, so a claude
# relaunched elsewhere in the pane, or a cd between repeated /clears, shows
# under the old project just until its first prompt.
session_cwd_dir() {
    _session_cwd_set "$1"
    echo "$SESSION_CWD"
}

# The same into SESSION_CWD, for a list build. Call it bare.
SESSION_CWD=""
_session_cwd_set() {
    local session_id="$1" jsonl cwd="" claude_id launch_id="${1#tower_}"
    # Through the build's memo (lib/list-snapshot.sh): the Navigator asks
    # this of every row of every rebuild.
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    if _memo_jsonl "$claude_id"; then
        _memo_cwd "$MEMO_JSONL" && cwd="$MEMO_CWD"
    fi
    if [[ -z "$cwd" && "$claude_id" != "$launch_id" ]] && _memo_jsonl "$launch_id"; then
        _memo_cwd "$MEMO_JSONL" && cwd="$MEMO_CWD"
    fi
    if [[ -z "$cwd" ]] && load_metadata "$session_id" 2>/dev/null; then
        cwd="$META_LAUNCH_DIR"
    fi
    if [[ -n "$cwd" ]] && _memo_canon "$cwd"; then
        cwd="$MEMO_CANON"
    fi
    SESSION_CWD="$cwd"
}

# The project a session is listed under: session_cwd_dir, with a worktree
# replaced by its repository (project_root_dir, #154).
session_project_dir() {
    local cwd
    cwd=$(session_cwd_dir "$1")
    [[ -n "$cwd" ]] && cwd=$(project_root_dir "$cwd")
    echo "$cwd"
}

# Number of registered sessions whose project dir is DIR.
project_session_count() {
    local want n=0 id
    want=$(canon_project_dir "$1") || {
        echo 0
        return 0
    }
    want=$(project_root_dir "$want")
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        [[ "$(session_project_dir "$id")" == "$want" ]] && n=$((n + 1))
    done < <(list_metadata)
    echo "$n"
}

# Set (or with an empty name, remove) the Navigator display name of a
# registered session: the session_name= line in its metadata. Rewrites only
# that line, atomically, for the same reason record_live_id does -- the
# Navigator's background rebuild reads these files at any moment, and
# save_metadata would both re-stamp created_at (the row would look
# "starting" again) and leave a half-written file visible. Newlines in the
# name are folded to spaces so the file stays one key per line.
# Returns 1 when the session has no metadata.
set_session_name() {
    local session_id="$1" name="${2:-}"
    local metadata_file="${TOWER_METADATA_DIR}/${session_id}.meta"
    [[ -f "$metadata_file" ]] || return 1
    name="${name//$'\n'/ }"
    name="${name//$'\r'/ }"
    local tmp="${metadata_file}.$$" rc=0
    # if/then rather than a trailing `&& mv`: a caller that still has set -e
    # (the Navigator loops) must not die on a failed mv.
    if {
        grep -v '^session_name=' "$metadata_file" || true
        [[ -n "$name" ]] && echo "session_name=${name}"
        true
    } >"$tmp" 2>/dev/null && mv -f "$tmp" "$metadata_file"; then
        rc=0
    else
        rc=1
    fi
    rm -f "$tmp" 2>/dev/null
    return $rc
}

# The Tower session (tower_<uuid>) whose pane this process runs in, for
# `tower rename` without --session. Prints nothing and fails outside tmux, in
# a pane on another server (the user's own tmux, the Navigator), or in a pane
# of a session that is not Tower's. The socket is checked by name against
# TOWER_SESSION_SOCKET rather than trusting $TMUX alone, because the pane id
# in TMUX_PANE is only meaningful on the server that issued it.
current_tower_session() {
    [[ -n "${TMUX:-}" && -n "${TMUX_PANE:-}" ]] || return 1
    local sock="${TMUX%%,*}"
    [[ "${sock##*/}" == "$TOWER_SESSION_SOCKET" ]] || return 1
    # Ask the very server $TMUX names (-S path), not `-L name` resolved
    # under this process's TMUX_TMPDIR: the pane id is only meaningful there.
    local name
    name=$(TMUX= tmux -S "$sock" display-message -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null) || return 1
    [[ "$name" == tower_* ]] || return 1
    echo "$name"
}

# A random v4 uuid for a new Tower session id (claude --session-id takes it).
generate_uuid() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr '[:upper:]' '[:lower:]'
    elif [[ -r /proc/sys/kernel/random/uuid ]]; then
        cat /proc/sys/kernel/random/uuid
    else
        handle_error "Cannot generate a UUID (need uuidgen or /proc/sys/kernel/random/uuid)"
        return 1
    fi
}

# List all metadata files
# Returns:
#   List of session IDs with metadata
list_metadata() {
    ensure_metadata_dir

    for meta_file in "${TOWER_METADATA_DIR}"/*.meta; do
        if [[ -f "$meta_file" ]]; then
            basename "$meta_file" .meta
        fi
    done
}

# Check if session has metadata
# Arguments:
#   $1 - Session ID
# Returns:
#   0 if exists, 1 if not
has_metadata() {
    local session_id="$1"
    [[ -f "${TOWER_METADATA_DIR}/${session_id}.meta" ]]
}

# ============================================================================
# Safe Command Execution
# ============================================================================
# Wrappers for commands that might fail, with proper error handling

# Safe tmux command execution with error handling
# Arguments:
#   $@ - tmux command and arguments
# Returns:
#   0 on success, 1 on failure
safe_tmux() {
    local cmd="$1"
    shift

    debug_log "Executing: tmux $cmd $*"

    if ! tmux "$cmd" "$@" 2>/dev/null; then
        debug_log "tmux command failed: $cmd $*"
        return 1
    fi
    return 0
}

# Safe git command execution with error handling
# Arguments:
#   $@ - git command and arguments
# Returns:
#   0 on success, 1 on failure
safe_git() {
    local cmd="$1"
    shift

    debug_log "Executing: git $cmd $*"

    if ! git "$cmd" "$@" 2>/dev/null; then
        debug_log "git command failed: $cmd $*"
        return 1
    fi
    return 0
}

# Execute command with timeout
# Arguments:
#   $1 - Timeout in seconds
#   $@ - Command to execute
# Returns:
#   Command exit code or 124 on timeout
run_with_timeout() {
    local timeout="$1"
    shift

    if command -v timeout &>/dev/null; then
        timeout "$timeout" "$@"
    else
        # Fallback if timeout command not available
        "$@"
    fi
}

# ============================================================================
# Loading Spinner
# ============================================================================
# Visual feedback for long-running operations

# Spinner characters for animation
readonly SPINNER_CHARS="⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"

# Global variable to track spinner process
SPINNER_PID=""

# Start spinner in background
# Arguments:
#   $1 - Message to display
start_spinner() {
    local msg="${1:-Processing...}"

    # Don't start if already running
    [[ -n "$SPINNER_PID" ]] && return 0

    # Show initial message in tmux status
    tmux display-message "⏳ $msg" 2>/dev/null || true

    # Start background spinner process
    (
        local i=0
        local chars_len=${#SPINNER_CHARS}
        while true; do
            local char="${SPINNER_CHARS:i%chars_len:1}"
            printf "\r%s %s " "$char" "$msg" >&2
            ((i++)) || true
            sleep 0.1
        done
    ) &
    SPINNER_PID=$!
    disown "$SPINNER_PID" 2>/dev/null || true

    debug_log "Started spinner (PID: $SPINNER_PID) with message: $msg"
}

# Stop spinner and show result
# Arguments:
#   $1 - Exit status (0 for success, non-zero for error)
#   $2 - Success message (optional)
#   $3 - Error message (optional)
stop_spinner() {
    local status="${1:-0}"
    local success_msg="${2:-Done}"
    local error_msg="${3:-Failed}"

    # Kill spinner process if running
    if [[ -n "$SPINNER_PID" ]]; then
        kill "$SPINNER_PID" 2>/dev/null || true
        wait "$SPINNER_PID" 2>/dev/null || true
        SPINNER_PID=""
        # Clear the spinner line
        printf "\r\033[K" >&2
    fi

    debug_log "Stopped spinner with status: $status"

    if [[ "$status" -eq 0 ]]; then
        printf "%b✓ %s%b\n" "$C_GREEN" "$success_msg" "$C_RESET" >&2
        tmux display-message "✓ $success_msg" 2>/dev/null || true
    else
        printf "%b✗ %s%b\n" "$C_RED" "$error_msg" "$C_RESET" >&2
        tmux display-message "✗ $error_msg" 2>/dev/null || true
    fi
}

# Execute command with spinner
# Arguments:
#   $1 - Message to display during execution
#   $2... - Command and arguments to execute
# Returns:
#   Command exit code
with_spinner() {
    local msg="$1"
    shift

    start_spinner "$msg"

    local output exit_code
    output=$("$@" 2>&1)
    exit_code=$?

    stop_spinner "$exit_code" "$msg" "$msg failed"

    # Output the command output if any
    [[ -n "$output" ]] && echo "$output"

    return "$exit_code"
}

# Cleanup spinner on script exit
_cleanup_spinner() {
    if [[ -n "$SPINNER_PID" ]]; then
        kill "$SPINNER_PID" 2>/dev/null || true
        printf "\r\033[K" >&2
    fi
}
trap _cleanup_spinner EXIT

# ============================================================================
# Validation Helpers
# ============================================================================

# Validate session name format
# Arguments:
#   $1 - Session name to validate
# Returns:
#   0 if valid, 1 if invalid
validate_session_name() {
    local name="$1"

    # Must not be empty
    if [[ -z "$name" ]]; then
        debug_log "Session name is empty"
        return 1
    fi

    # Must not exceed max length
    if [[ ${#name} -gt 64 ]]; then
        debug_log "Session name too long: ${#name} > 64"
        return 1
    fi

    # Must contain only allowed characters
    if [[ ! "$name" =~ ^[a-zA-Z0-9_-]+$ ]]; then
        debug_log "Session name contains invalid characters: $name"
        return 1
    fi

    return 0
}

# Check if session exists on default server
# Arguments:
#   $1 - Session ID
# Returns:
#   0 if exists, 1 if not
session_exists() {
    local session_id="$1"
    session_tmux has-session -t "$session_id" 2>/dev/null
}

# ============================================================================
# Session State Detection (v3.0 - Idempotent)
# ============================================================================
# Session states (simplified for idempotency):
#   Active ( )  - tmux session exists (blank: nothing to do, #130)
#   Dormant (○) - Metadata exists but no tmux session
#
# Note: "exited" state was removed. If tmux session exists, it's active.
# Claude's running state is an internal detail, not Navigator's concern.

readonly STATE_ACTIVE="active"
readonly STATE_DORMANT="dormant"
readonly STATE_BUSY="busy"
readonly STATE_DEAD="dead"
readonly STATE_LOST="lost"
readonly STATE_EXTERNAL="external"
# Stopped session with output produced since it was last viewed. A state
# of its own, not a separate mark: the left icon says all of dormant /
# waiting / processing / new-message in one place.
readonly STATE_NEWMSG="newmsg"
# Transitional states. Neither is a property of the session so much as of an
# operation in flight over it, and both exist so the list can say what is
# happening instead of silently rearranging itself.
#   starting - launched, but Claude has not written a transcript yet
#   deleting - a delete is running against this row right now
readonly STATE_STARTING="starting"
readonly STATE_DELETING="deleting"

readonly ICON_STATE_ACTIVE=" "
readonly ICON_STATE_DORMANT="○"
readonly ICON_STATE_BUSY="●"
readonly ICON_STATE_DEAD="✗"
readonly ICON_STATE_LOST="?"
readonly ICON_STATE_EXTERNAL="◇"
readonly ICON_STATE_NEWMSG="•"
readonly ICON_STATE_STARTING="◐"
# Not a state: replaces the state icon until a Tower-created session is
# opened once (#151, see mark_session_new).
readonly ICON_STATE_NEW="✚"
# Not a state either: replaces the state icon while the session carries the
# done mark (#186, see mark_session_done).
readonly ICON_STATE_DONE="✔"
readonly ICON_STATE_DELETING="⌫"

# Cheap 2-state check (active/dormant), for callers that don't need
# busy-granularity. See get_display_state (claude-sessions.sh) for the
# full 5-state (busy/active/dormant/dead/lost) Navigator-facing check.
# Arguments:
#   $1 - Session ID (with tower_ prefix)
# Returns:
#   State string: active or dormant (empty if not exists)
# Idempotent: Uses has-session for reliable existence check
get_session_state() {
    local session_id="$1"

    # Check if tmux session exists using has-session (most reliable)
    if session_tmux has-session -t "$session_id" 2>/dev/null; then
        echo "$STATE_ACTIVE"
        return 0
    fi

    # Session doesn't exist - check if metadata exists (Dormant)
    if has_metadata "$session_id"; then
        echo "$STATE_DORMANT"
        return 0
    fi

    # Neither session nor metadata exists
    return 0
}

# Get state icon
#
# Used by the static views (tile, tail, session-list). The Navigator does NOT
# call this: its busy rows carry a placeholder that the render loop swaps for
# the current spinner frame every tick, so it composes icons inline instead.
# ICON_STATE_BUSY is therefore the still-frame form of busy, seen only where
# nothing is animating.
#
# Arguments:
#   $1 - State string
# Returns:
#   Icon character
get_state_icon() {
    local state="$1"
    case "$state" in
        "busy") echo "$ICON_STATE_BUSY" ;;
        "$STATE_ACTIVE") echo "$ICON_STATE_ACTIVE" ;;
        "$STATE_DORMANT") echo "$ICON_STATE_DORMANT" ;;
        "dead") echo "$ICON_STATE_DEAD" ;;
        "lost") echo "$ICON_STATE_LOST" ;;
        "$STATE_EXTERNAL") echo "$ICON_STATE_EXTERNAL" ;;
        "$STATE_NEWMSG") echo "$ICON_STATE_NEWMSG" ;;
        "$STATE_STARTING") echo "$ICON_STATE_STARTING" ;;
        "$STATE_DELETING") echo "$ICON_STATE_DELETING" ;;
        *) echo "?" ;;
    esac
}

# ============================================================================
# Session List (v2.0)
# ============================================================================

# Every tower session id, live ones first, then registered ones with no
# tmux session. One per line, no state: for callers that judge each session
# their own way (the queue) and would only throw get_display_state away.
list_all_session_ids() {
    local -A seen=()
    local session_id

    local names
    if [[ -n "${TOWER_SNAP_READY:-}" ]]; then
        names="$TOWER_SNAP_NAMES"
    else
        names=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null) || names=""
    fi
    while IFS= read -r session_id; do
        [[ -z "$session_id" ]] && continue
        [[ "$session_id" != tower_* ]] && continue
        seen["$session_id"]=1
        echo "$session_id"
    done <<<"$names"

    local meta_file
    for meta_file in "${TOWER_METADATA_DIR}"/*.meta; do
        [[ -f "$meta_file" ]] || continue
        session_id="${meta_file##*/}"
        session_id="${session_id%.meta}"
        [[ -n "${seen[$session_id]:-}" ]] && continue
        echo "$session_id"
    done
}

# List all tower sessions. Output: session_id:state
# state: busy|active|dormant|dead|lost
list_all_sessions() {
    local session_id state
    while IFS= read -r session_id; do
        # tower_capture: $(...) without the fork, inside a build.
        tower_capture state get_display_state "$session_id"
        echo "${session_id}:${state}"
    done < <(list_all_session_ids)
}

# ============================================================================
# Session Operations (v2.0)
# ============================================================================

# Wait for shell prompt to be ready in a pane
# Uses tmux capture-pane to check for prompt characters
_wait_for_shell_ready() {
    local session_id="$1"
    local max_attempts=30  # 3 seconds max (30 * 0.1s)
    local attempt=0

    while [[ $attempt -lt $max_attempts ]]; do
        # Capture pane content and check for common prompt indicators
        local content
        content=$(session_tmux capture-pane -t "$session_id" -p 2>/dev/null || echo "")

        # Check for prompt characters: $, >, ❯, %, #
        if [[ "$content" =~ [\$\>❯%#][[:space:]]*$ ]]; then
            debug_log "Shell ready after $attempt attempts"
            return 0
        fi

        sleep 0.1
        ((attempt++)) || true  # Prevent exit on attempt=0 (returns 1 with set -e)
    done

    # Timeout - proceed anyway but log warning
    debug_log "Shell readiness timeout after $max_attempts attempts"
    return 0
}

# Start a tmux session running Claude for a known session ID.
# Arguments:
#   $1 - Tower session ID (tower_<uuid>)
#   $2 - Working directory (must exist; --resume only finds the session there)
#   $3 - Mode: "new" (claude --session-id) or "resume" (claude --resume)
# The program Tower types into a new pane, with its first word resolved to an
# absolute path. The pane's shell inherits the PATH of whoever ran
# new-session, and from an ssh login shell that PATH has no ~/.local/bin — so
# a bare `claude` typed into the pane was "command not found", but only when
# the session was opened through Tower (#50). Resolve here, in Tower's own
# process, and fall back to ~/.local/bin (where the claude installer puts it)
# when even this process cannot see it. Returns 1 if it is nowhere.
_resolve_tower_program() {
    local prog rest
    # Split on whitespace the way the pane's shell would (spaces or tabs).
    read -r prog rest <<<"$TOWER_PROGRAM"
    local path=""
    if [[ "$prog" == */* ]]; then
        path="$prog"
    elif path=$(command -v -- "$prog" 2>/dev/null) && [[ -n "$path" ]]; then
        :
    elif [[ -x "$HOME/.local/bin/$prog" ]]; then
        path="$HOME/.local/bin/$prog"
    else
        return 1
    fi
    # The result is typed into a shell, so quote it: a resolved path with a
    # space in it would otherwise be split there — a case the bare `claude`
    # used to survive because the pane's own lookup never saw the path.
    printf '%q' "$path"
    [[ -n "$rest" ]] && printf ' %s' "$rest"
    return 0
}

# PATH for a new pane: the caller's PATH with ~/.local/bin in front when it
# exists and is missing, so a claude the user types by hand resolves too.
_pane_path() {
    local p="$PATH" local_bin="$HOME/.local/bin"
    if [[ -d "$local_bin" ]] && [[ ":$p:" != *":$local_bin:"* ]]; then
        p="$local_bin:$p"
    fi
    printf '%s' "$p"
}

# Optional $4: a file whose contents become the program's first prompt
# (`tower open --prompt`). The pane is told to read the file -- the text
# itself never crosses the send-keys / shell-quoting boundary, so a summary
# with quotes, dollars or newlines arrives intact.
# Mode "copy" takes $5, the claude id of the conversation to continue: the
# new session resumes it under its own id (--fork-session), so the source
# transcript is only read.
start_claude_session() {
    local session_id="$1"
    local working_dir="$2"
    local mode="$3"
    local prompt_file="${4:-}"
    local fork_from="${5:-}"
    local profile="${6:-$PROFILE_CLAUDE}"
    local claude_id="${session_id#tower_}"

    if [[ ! -d "$working_dir" ]]; then
        handle_error "Directory not found: ${working_dir} — press D to unregister"
        return 1
    fi

    if session_tmux has-session -t "$session_id" 2>/dev/null; then
        handle_info "Session already running: ${claude_id:0:7}"
        return 0
    fi

    # Check the profile before anything is created: an unusable one must
    # leave no tmux session behind and not fall back to claude (REQ-012-003).
    if ! profile_load "$profile"; then
        if [[ "$mode" == new ]]; then
            handle_error "$PROFILE_ERR (--profile claude starts it with Claude)"
        else
            handle_error "$PROFILE_ERR (tower profile switch can change the session's profile)"
        fi
        return 1
    fi

    if ! profile_settings_ok "$working_dir"; then
        handle_error "$PROFILE_ERR"
        return 1
    fi

    # Resolve before creating anything: a session whose pane says
    # "command not found" is worse than no session.
    local program
    if ! program=$(_resolve_tower_program); then
        handle_error "Cannot find ${TOWER_PROGRAM%% *} on PATH or in ~/.local/bin (set CLAUDE_TOWER_PROGRAM to its full path)"
        return 1
    fi

    # Refuse to resume a conversation a claude process already runs (#176):
    # both would append to one transcript and the two sessions would merge.
    local resume_id="" running_pid=""
    if [[ "$mode" == "resume" ]]; then
        resume_id=$(live_claude_id "$session_id")
        running_pid=$(conversation_running_pid "$resume_id")
        if [[ -n "$running_pid" ]]; then
            _log_to_file "WARN" "resume refused: $session_id would resume $resume_id, already running as pid $running_pid"
            handle_error "Conversation ${resume_id:0:8} is already running (pid $running_pid); resuming it here would merge two sessions"
            return 1
        fi
    fi

    _scrub_session_server_env

    if ! session_tmux new-session -d -s "$session_id" -c "$working_dir" -e "PATH=$(_pane_path)" \
        -e "CLAUDE_TOWER_SESSION_ID=$session_id"; then
        handle_error "Failed to create tmux session"
        return 1
    fi
    hook_state_clear "$session_id"
    session_hooks_flag_set
    program+="$HOOKS_FLAG"

    # The project is remembered from here on, with or without sessions.
    register_project "$working_dir" || true

    local claude_cmd
    if [[ "$mode" == "resume" ]]; then
        # Resume the session the user was last in there, which after a
        # /clear is not the one this row was launched with.
        claude_cmd="$program --resume $resume_id"
    elif [[ "$mode" == "copy" ]]; then
        # --session-id with --resume is refused unless --fork-session is
        # also given; the three together name the copy's id up front, which
        # is what lets the registry entry match the transcript it writes.
        claude_cmd="$program --resume $fork_from --fork-session --session-id $claude_id"
    else
        claude_cmd="$program --session-id $claude_id"
        if [[ -n "$prompt_file" ]]; then
            claude_cmd+=" \"\$(cat $(printf '%q' "$prompt_file"))\""
            # Claude takes it once it has started, and after the folder-trust
            # dialog where there is one.
            session_sender_mark "$session_id" 900
        fi
    fi

    # Record the session's profile before the launch command is typed, so a
    # rebuild during start-up already shows the mark; undo it if the type
    # fails, so a session never carries a profile it did not start with.
    local old_profile="" pane_cmd
    profile_of_set "$session_id" && old_profile="$PROFILE_OF"
    profile_save "$session_id" "$profile" || {
        handle_error "Could not save the session's profile"
        return 1
    }
    pane_cmd=$(profile_launch_cmd "$profile" "$claude_cmd")
    if [[ -n "${TOWER_START_DETACH:-}" ]]; then
        # The caller cannot wait: Navigator's r holds the key loop while it
        # runs, and a login shell can take six seconds to show its prompt
        # (#138). Everything that can fail visibly has been checked above;
        # what is left is waiting and typing, so it goes to the background.
        # Its output goes nowhere: a caller reading this function's output
        # through $(...) would otherwise wait for the background to finish.
        # It ignores SIGHUP: it shares the Navigator pane's terminal, and a
        # respawned or closed pane would otherwise kill it before it types,
        # leaving a bare shell where claude should be. disown alone does not
        # stop that signal.
        (
            trap '' HUP
            set +e
            if _type_claude_command "$session_id" "$pane_cmd"; then
                exec "$TOWER_TRUST_WATCH" "$session_id" "$working_dir"
            fi
            profile_save "$session_id" "$old_profile" 2>/dev/null || true
            _log_to_file "WARN" "Could not type claude into $session_id"
        ) </dev/null >/dev/null 2>&1 &
        disown 2>/dev/null || true
    else
        # Return the failure explicitly: a caller in an `||` list (restore of
        # several ids) runs this with set -e off, and a failed type would
        # otherwise be reported as started.
        if ! _type_claude_command "$session_id" "$pane_cmd"; then
            profile_save "$session_id" "$old_profile" 2>/dev/null || true
            return 1
        fi
        # Answer the folder-trust dialog in the background (#194): a restore
        # of many sessions should not wait on each one's start-up screen.
        # exec, not a subshell: see trust-watch.sh for the descriptor it
        # would otherwise hold open.
        (exec "$TOWER_TRUST_WATCH" "$session_id" "$working_dir") </dev/null >/dev/null 2>&1 &
        disown 2>/dev/null || true
    fi

    # Opened again after it was done: it is stopped again when left (#271).
    if is_session_done "$session_id"; then stop_done_queue "$session_id"; fi
    handle_success "Session started: ${claude_id:0:7}"
}

# Wait for the new pane's shell, clear it, and type command $2 into session
# $1. Split from start_claude_session so the wait can run in the background.
# $3, optional: the pane to type into, for a session that may have another
# window in front.
_type_claude_command() {
    local session_id="$1" claude_cmd="$2" target="${3:-$1}"
    _wait_for_shell_ready "$target"
    session_tmux send-keys -t "$target" C-l || return 1
    _wait_for_shell_ready "$target"
    # C-u drops anything already on the line: with the wait in the
    # background, the user can enter the pane and type before this runs, and
    # the command would be appended to their text.
    session_tmux send-keys -t "$target" C-u || return 1
    session_tmux send-keys -t "$target" "$claude_cmd" C-m
}

# Restore a dormant session (resume in its jsonl-derived launch cwd).
restore_session() {
    local session_id="$1"

    if session_tmux has-session -t "$session_id" 2>/dev/null; then
        handle_info "Session is already active: ${session_id#tower_}"
        return 1
    fi

    if ! has_metadata "$session_id"; then
        handle_error "Session does not exist: ${session_id#tower_}"
        return 1
    fi

    local claude_id
    claude_id=$(live_claude_id "$session_id")
    local jsonl
    if ! jsonl=$(find_session_jsonl "$claude_id"); then
        handle_error "Claude transcript not found (auto-deleted after ~30 days) — press D to unregister"
        return 1
    fi

    local cwd
    cwd=$(get_session_cwd "$jsonl" || true)
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        handle_error "Directory not found: ${cwd:-unknown} — press D to unregister"
        return 1
    fi

    local profile="$PROFILE_CLAUDE"
    profile_of_set "$session_id" && profile="$PROFILE_OF"
    start_claude_session "$session_id" "$cwd" "resume" "" "" "$profile" || return 1
    group_conductor_back "$session_id"
}

# Copy a session (value/003-nav-keys): a new Tower session in the source's
# directory that continues its conversation under a new id. Named after the
# source with " copy" appended ("copy" when the source has no name). Prints
# the new tower_ id on stdout; refuses, with the reason, when there is no
# transcript to continue or the source runs outside Tower.
copy_session() {
    local src="$1" src_claude jsonl cwd uuid name
    if ! has_metadata "$src"; then
        handle_error "Not a Tower session: ${src#tower_}"
        return 1
    fi
    if [[ "$(get_display_state "$src")" == "external" ]]; then
        handle_error "Running outside Tower (◇) — copy it from its own terminal"
        return 1
    fi
    src_claude=$(live_claude_id "$src")
    if ! jsonl=$(find_session_jsonl "$src_claude"); then
        handle_error "No conversation transcript yet — nothing to copy"
        return 1
    fi
    cwd=$(get_session_cwd "$jsonl" || true)
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        handle_error "Directory not found: ${cwd:-unknown}"
        return 1
    fi
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    load_metadata "$src" 2>/dev/null || true
    name="${META_SESSION_NAME:+$META_SESSION_NAME copy}"
    name="${name:-copy}"
    uuid=$(generate_uuid) || return 1
    local profile="$PROFILE_CLAUDE"
    profile_of_set "$src" && profile="$PROFILE_OF"
    start_claude_session "tower_${uuid}" "$cwd" "copy" "" "$src_claude" "$profile" >&2 || return 1
    save_metadata "tower_${uuid}" "$name" "$cwd"
    mark_session_new "tower_${uuid}"
    group_inherit "$src" "tower_${uuid}" || true
    printf '%s\n' "tower_${uuid}"
}

# Delete a session: kill tmux + remove registry entry.
# Claude's transcript is never touched (re-add via `n` until Claude's
# ~30-day cleanup removes it).
delete_session() {
    local session_id="$1"
    local force="${2:-}"

    local state
    state=$(get_display_state "$session_id")

    if [[ -z "$state" ]]; then
        handle_error "Session does not exist: ${session_id#tower_}"
        return 1
    fi

    if [[ "$force" != "force" && "$force" != "--force" && "$force" != "-f" ]]; then
        if ! confirm "Delete session '${session_id#tower_}'?"; then
            handle_info "Cancelled"
            return 1
        fi
    fi

    local done=false
    is_session_done "$session_id" && done=true
    session_event_facts "$session_id"

    session_tmux kill-session -t "$session_id" 2>/dev/null || true
    delete_metadata "$session_id"

    handle_success "Session deleted: ${session_id#tower_}"
    session_event_write removed "$session_id" ",\"done\":$done"
}

# Restart Claude in a session
# Arguments:
#   $1 - Session ID
# Returns:
#   0 on success, 1 on failure
restart_session() {
    local session_id="$1"

    local state
    state=$(get_session_state "$session_id")

    if [[ "$state" == "$STATE_DORMANT" ]]; then
        # Restore dormant session
        restore_session "$session_id"
        return $?
    fi

    if [[ -z "$state" ]]; then
        handle_error "Session does not exist: ${session_id#tower_}"
        return 1
    fi

    local profile="$PROFILE_CLAUDE"
    profile_of_set "$session_id" && profile="$PROFILE_OF"
    if ! profile_load "$profile"; then
        handle_error "$PROFILE_ERR"
        return 1
    fi

    # Kill current process and start Claude again (on session server)
    session_tmux send-keys -t "$session_id" C-c 2>/dev/null || true
    sleep 0.5

    local program
    if ! program=$(_resolve_tower_program); then
        handle_error "Cannot find ${TOWER_PROGRAM%% *} on PATH or in ~/.local/bin (set CLAUDE_TOWER_PROGRAM to its full path)"
        return 1
    fi
    hook_state_clear "$session_id"
    session_hooks_flag_set
    local claude_cmd="$program$HOOKS_FLAG --resume ${session_id#tower_}"
    claude_cmd=$(profile_launch_cmd "$profile" "$claude_cmd")

    session_tmux send-keys -t "$session_id" "$claude_cmd" C-m

    handle_success "Session restarted: ${session_id#tower_}"
}

# Send input to a session
# Arguments:
#   $1 - Session ID
#   $2 - Input text
# Returns:
#   0 on success, 1 on failure
send_to_session() {
    local session_id="$1"
    local input="$2"

    local state
    state=$(get_session_state "$session_id")

    if [[ "$state" == "$STATE_DORMANT" || -z "$state" ]]; then
        handle_error "Session is not active: ${session_id#tower_}"
        return 1
    fi

    session_tmux send-keys -t "$session_id" "$input" C-m
}

# ============================================================================
# Interactive read loop guard
# ============================================================================
# Every view (list/tile) runs a `read -rsn1 -t <interval>` loop.
# That read normally either gets a key (exit 0) or times out (exit >128).
# But if the controlling terminal vanishes — the tmux client/server died and
# left this process orphaned — read hits EOF and returns exit 1 *instantly*,
# every iteration. The interval-paced loop becomes a CPU-pinning busy-spin
# that can survive for days (observed: an 8-day-old orphan burning 40% CPU).
#
# nav_read_key wraps the timed read and classifies the outcome so callers can
# tell "key" / "timeout" / "terminal gone" apart, and bails out when a run of
# instant EOFs proves the pane is gone (a real idle user only ever times out).
#
# Usage:
#   nav_read_key VARNAME <interval>
#   rc=$?   # 0 = got a key (in VARNAME); 1 = timeout; 2 = terminal gone, exit
# Keeps its EOF streak in the caller-visible NAV_EOF_STREAK so the count
# persists across loop iterations.
NAV_EOF_STREAK=0
readonly NAV_EOF_LIMIT="${TOWER_NAV_EOF_LIMIT:-20}"

nav_read_key() {
    local __var="$1" __interval="$2" __rc=0
    # IFS= so a pressed Tab (\t) survives — the default IFS contains TAB and
    # would split it into the empty string.
    # shellcheck disable=SC2229  # read into the named variable by design
    IFS= read -rsn1 -t "$__interval" "$__var" || __rc=$?
    if [[ $__rc -eq 0 ]]; then
        NAV_EOF_STREAK=0
        return 0
    fi
    if [[ $__rc -gt 128 ]]; then
        NAV_EOF_STREAK=0
        return 1 # genuine timeout
    fi
    # Non-timeout failure: EOF / closed stdin.
    NAV_EOF_STREAK=$((NAV_EOF_STREAK + 1))
    if [[ $NAV_EOF_STREAK -ge $NAV_EOF_LIMIT ]]; then
        return 2 # terminal is gone — caller should exit, not spin
    fi
    return 1 # transient; treat like a timeout tick for now
}

# ============================================================================
# Claude session derivation (jsonl parsing)
# ============================================================================
# shellcheck source=events.sh
source "${BASH_SOURCE[0]%/*}/events.sh"
# shellcheck source=session-events.sh
source "${BASH_SOURCE[0]%/*}/session-events.sh"
# shellcheck source=list-snapshot.sh
source "${BASH_SOURCE[0]%/*}/list-snapshot.sh"
# shellcheck source=claude-sessions.sh
source "${BASH_SOURCE[0]%/*}/claude-sessions.sh"
# shellcheck source=session-attention.sh
source "${BASH_SOURCE[0]%/*}/session-attention.sh"
# shellcheck source=trust-dialog.sh
source "${BASH_SOURCE[0]%/*}/trust-dialog.sh"
# shellcheck source=profiles.sh
source "${BASH_SOURCE[0]%/*}/profiles.sh"
# shellcheck source=account-dialog.sh
source "${BASH_SOURCE[0]%/*}/account-dialog.sh"
# shellcheck source=groups.sh
source "${BASH_SOURCE[0]%/*}/groups.sh"
# shellcheck source=group-notices.sh
source "${BASH_SOURCE[0]%/*}/group-notices.sh"
# shellcheck source=stop-done.sh
source "${BASH_SOURCE[0]%/*}/stop-done.sh"
TOWER_TRUST_WATCH="$(cd "${BASH_SOURCE[0]%/*}/../scripts" && pwd)/trust-watch.sh"
