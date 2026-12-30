#!/usr/bin/env bash
# navigator-view.sh - Right pane: Real-time view of selected session
#
# This script runs in the right pane of Navigator.
# It connects to the selected session in the default tmux server using a nested tmux.
# When Escape is pressed, the inner tmux detaches and this script re-attaches to the
# (possibly new) selected session.
#
# The key insight: This creates a "tmux in tmux" setup where:
#   - Outer tmux: Navigator server (-L claude-tower)
#   - Inner tmux: Connection to default server's session

# Use pipefail but handle errors gracefully instead of exiting
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/common.sh"
# shellcheck source=../lib/quick-cmd.sh
source "$SCRIPT_DIR/../lib/quick-cmd.sh"

# Error handler - log and continue instead of exiting
handle_script_error() {
    local line="$1"
    error_log "navigator-view.sh: Error at line $line"
    # Don't exit - the main loop will continue
}

# ============================================================================
# Configuration
# ============================================================================

# Ensure absolute path for view-focus.conf (important for nested tmux)
CONF_DIR="$(cd "$SCRIPT_DIR/../conf" 2>/dev/null && pwd)"
readonly CONF_DIR
readonly INNER_CONF="$CONF_DIR/view-focus.conf"

# Log script startup
info_log "Navigator view pane started (PID: $$)"
info_log "SCRIPT_DIR: $SCRIPT_DIR"
info_log "CONF_DIR: $CONF_DIR"
info_log "INNER_CONF path: $INNER_CONF"
info_log "INNER_CONF exists: $([[ -f "$INNER_CONF" ]] && echo yes || echo no)"
info_log "Current TMUX: ${TMUX:-<unset>}"

# ============================================================================
# Preview Functions
# ============================================================================

# Show placeholder when no session is selected
show_placeholder() {
    clear
    echo ""
    echo "  ┌───────────────────────────────────────┐"
    echo "  │                                       │"
    echo "  │   Select a session to view            │"
    echo "  │                                       │"
    echo "  │   Use j/k to navigate                 │"
    echo "  │   Press Enter to attach               │"
    echo "  │                                       │"
    echo "  └───────────────────────────────────────┘"
    echo ""
}

# The moving card (#205): what the view shows while j/k is moving the cursor.
# Only what can be drawn without a fork — the row's name and directory from
# its metadata file — so passing over a row costs the session server nothing.
# Drawn like the project card (home + clear-to-end-of-line, no `clear`), so a
# burst of rows does not flicker.
show_moving_card() {
    local id="$1" name="" dir="" eol=$'\033[K'
    if [[ "$id" == dir:* || "$id" == dir@* ]]; then
        dir="${id#dir*:}"
        name="${dir%/}"
        name="${name##*/}"
    elif [[ "$id" == grp:* ]]; then
        groups_load
        name="${TOWER_GROUP_NAME[${id#grp:}]:-No group}"
    elif load_metadata "$id" 2>/dev/null; then
        name="$META_SESSION_NAME"
        dir="$META_LAUNCH_DIR"
    fi
    [[ -n "$name" ]] || name="$id"
    printf '\033[H'
    echo "${eol}"
    echo -e "  ${C_HEADER}${name}${C_RESET}${eol}"
    echo "${eol}"
    [[ -z "$dir" ]] || echo "  ${dir}${eol}"
    printf '\033[J'
}

# The project card: what the view shows while a project row is selected.
# Directory, git branch (when it is a repo), how many sessions Tower has
# there, and the one key that matters next.
show_project_card() {
    local dir="$1" dname branch="" n
    dname="${dir%/}"
    dname="${dname##*/}"
    [[ -z "$dname" ]] && dname="/"
    if [[ -d "$dir/.git" || -f "$dir/.git" ]]; then
        # symbolic-ref works before the first commit too (rev-parse HEAD does not).
        branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    fi
    n=$(project_session_count "$dir")
    # Home + clear-to-end-of-line per row + clear-to-end-of-screen, not
    # `clear`: this is redrawn on a timer while the cursor rests on the
    # project, and a full clear each time would flicker.
    local eol=$'\033[K'
    printf '\033[H'
    echo "${eol}"
    echo -e "  ${C_HEADER}${dname}${C_RESET}${eol}"
    echo "${eol}"
    echo "  Directory : $dir${eol}"
    if [[ ! -d "$dir" ]]; then
        echo -e "  ${C_RED}(directory not found — D removes it from the list)${C_RESET}${eol}"
    fi
    if [[ -n "$branch" ]]; then
        echo "  Branch    : $branch${eol}"
    fi
    echo "  Sessions  : $n session(s)${eol}"
    echo "${eol}"
    echo -e "  ${C_PANE}a / Enter: new session here    D: remove from list${C_RESET}${eol}"
    printf '\033[J'
}

# The group card (#239): what the view shows while a heading without a
# conductor is selected. What is missing, and the commands that change it.
show_group_card() {
    local gid="$1" name lead="" eol=$'\033[K'
    groups_load
    name="${TOWER_GROUP_NAME[$gid]:-}"
    printf '\033[H'
    echo "${eol}"
    if [[ -z "$name" ]]; then
        echo -e "  ${C_HEADER}No group${C_RESET}${eol}"
        echo "${eol}"
        echo "  Sessions that are in no group.${eol}"
        echo "${eol}"
        echo -e "  ${C_PANE}tower group join GROUP --session NAME   puts one in a group${C_RESET}${eol}"
        printf '\033[J'
        return 0
    fi
    lead="${TOWER_GROUP_CONDUCTOR[$gid]}"
    group_members_set "$gid"
    printf '  %b%s%b%s\n' "$C_HEADER" "$name" "$C_RESET" "$eol"
    echo "${eol}"
    echo "  Conductor : ${lead:-none}${eol}"
    echo "  Sessions  : ${#GROUP_MEMBERS[@]}${eol}"
    echo "${eol}"
    echo -e "  ${C_PANE}tower group conductor $gid --session NAME${C_RESET}${eol}"
    if ((${#GROUP_MEMBERS[@]} == 0)); then
        echo -e "  ${C_PANE}D: remove the group${C_RESET}${eol}"
    fi
    printf '\033[J'
}

# A `:` run, shown while the list's `:` prompt has it in the history
# (value/006-nav-quick-command): the instruction, the row it was sent from,
# how it ended, and what Claude said. Drawn like the project card (home +
# clear-to-eol), since it is redrawn while a run is still going.
show_quick_cmd_card() {
    local id="$1" dir="$QUICK_CMD_DIR/$1" eol=$'\033[K' row_id row_label row_dir mark when=""
    quick_cmd_state "$id"
    case "$QUICK_CMD_STATE" in
        ok) mark="✓ done" ;;
        running) mark="⋯ running" ;;
        *) mark="✗ failed" ;;
    esac
    if _quick_cmd_read "$dir/started" && [[ "$QUICK_CMD_LINE" =~ ^[0-9]+$ ]]; then
        _quick_cmd_strftime '%Y-%m-%d %H:%M' "$QUICK_CMD_LINE"
        when="$QUICK_CMD_TIME"
    fi
    IFS=$'\t' read -r row_id row_label row_dir <"$dir/row" 2>/dev/null || true
    _quick_cmd_slurp "$dir/prompt" || QUICK_CMD_TEXT=""

    # Every line is cut to the pane width and the card to its height, and the
    # last line has no newline: a card that ran past the bottom would scroll
    # on each redraw and push the instruction and State lines out of sight,
    # which are what someone looking at a failure needs first. Text from the
    # run goes through %s, never echo -e: an instruction may contain "\c".
    local cols rows width line ch cp cr
    local -a lines=()
    # The C_* colours hold backslash escapes meant for echo -e.
    printf -v ch '%b' "$C_HEADER"
    printf -v cp '%b' "$C_PANE"
    printf -v cr '%b' "$C_RESET"
    cols=$(_term_cols)
    rows=$(_term_lines)
    width=$((cols - 3))
    ((width < 10)) && width=10
    lines+=("")
    lines+=("  ${ch}:$(truncate_display "$QUICK_CMD_TEXT" "$width")${cr}")
    lines+=("")
    lines+=("  State : ${mark}   ${when}")
    lines+=("  Row   : $(truncate_display "${row_label:-${row_id:-(none)}}" $((width - 8)))")
    lines+=("  Dir   : $(truncate_display "${row_dir:-}" $((width - 8)))")
    lines+=("")
    if _quick_cmd_slurp "$dir/output"; then
        while IFS= read -r line; do
            # Most lines fit; measure only the ones that might not.
            ((${#line} * 2 > width)) && line=$(truncate_display "$line" "$width")
            lines+=("  ${line}")
        done <<<"$QUICK_CMD_TEXT"
    elif [[ "$QUICK_CMD_STATE" == running ]]; then
        lines+=("  ${cp}(still running — the result appears here when it ends)${cr}")
    fi
    if ((${#lines[@]} > rows)); then
        lines=("${lines[@]:0:rows-1}")
        lines+=("  ${cp}… (more lines in $dir/output)${cr}")
    fi
    printf '\033[H'
    local i last=$((${#lines[@]} - 1))
    for ((i = 0; i < last; i++)); do
        printf '%s%s\n' "${lines[$i]}" "$eol"
    done
    printf '%s%s\033[J' "${lines[$last]}" "$eol"
}

# Show error message
show_error() {
    local msg="$1"
    clear
    echo ""
    echo "  ┌───────────────────────────────────────┐"
    echo "  │  ⚠️  Preview Error                     │"
    echo "  │                                       │"
    printf "  │  %-37s │\n" "${msg:0:37}"
    echo "  │                                       │"
    echo "  │  Check log: ~/.claude-tower/metadata/ │"
    echo "  │  tower.log                            │"
    echo "  │                                       │"
    echo "  └───────────────────────────────────────┘"
    echo ""
}

# Show connecting message
show_connecting() {
    local session_id="$1"
    local name="${session_id#tower_}"

    clear
    echo ""
    echo "  ┌───────────────────────────────────────┐"
    echo "  │                                       │"
    printf "  │  Connecting to: %-20s │\n" "${name:0:20}"
    echo "  │                                       │"
    echo "  │  Press Escape to return to list       │"
    echo "  │                                       │"
    echo "  └───────────────────────────────────────┘"
    echo ""
}

# The done card (#186): what the view shows while a done session is selected
# and the list has the focus. The summary the session left is the point; the
# session's own screen is one i/Enter away.
show_done_card() {
    local session_id="$1" name="" title="" at when="" summary line keys
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    load_metadata "$session_id" 2>/dev/null && name="$META_SESSION_NAME"
    if [[ -z "$name" ]]; then
        title=$(get_session_title "$(live_claude_id "$session_id")" 2>/dev/null) || title=""
        name="${title:-${session_id#tower_}}"
    fi
    at=$(session_done_at "$session_id")
    if ((at > 0)); then
        when=$(date -d "@$at" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$at" '+%Y-%m-%d %H:%M' 2>/dev/null || true)
    fi
    summary=$(session_done_summary "$session_id" 2>/dev/null) || summary=""

    clear
    echo ""
    echo -e "  ${C_HEADER}✔ Done${C_RESET}  ${name}"
    [[ -n "$when" ]] && echo "  Marked done: $when"
    echo ""
    while IFS= read -r line; do
        echo "  $line"
    done <<<"$summary"
    echo ""
    done_card_line_set "$session_id"
    [[ -n "$DONE_CARD_LINE" ]] && echo "  $DONE_CARD_LINE"
    keys="i / Enter: open the session    "
    [[ "$DONE_CARD_LINE" == *"cannot be reopened"* ]] && keys=""
    echo -e "  ${C_PANE}${keys}D: delete it once you have checked${C_RESET}"
}

# Whether done session $1 still runs, as the card shows it, into
# DONE_CARD_LINE: why it does, or that it is stopped (#271). Empty while it
# only waits to be stopped: there is nothing to do about that.
DONE_CARD_LINE=""
done_card_line_set() {
    DONE_CARD_LINE=""
    if session_tmux has-session -t "=$1" 2>/dev/null; then
        if ! rest_read "$1"; then
            DONE_CARD_LINE="Still running: Tower does not stop it by itself (tower stop --done does)"
        elif [[ -n "$REST_WHY" ]]; then
            DONE_CARD_LINE="Still running: $REST_WHY"
        fi
        return 0
    fi
    case "$(get_display_state "$1")" in
        dormant) DONE_CARD_LINE="Stopped. Opening it continues the conversation." ;;
        external) DONE_CARD_LINE="It runs outside Tower." ;;
        dead | lost) DONE_CARD_LINE="Stopped. It cannot be reopened: its transcript or directory is gone." ;;
    esac
}

# What the card of done session $1 depends on, into DONE_KEY: the mark, whether
# it runs, and why. Asked every two seconds, so it leaves out the state of a
# stopped one, which costs most of a second to tell.
DONE_KEY=""
done_card_key_set() {
    local runs=0
    if session_tmux has-session -t "=$1" 2>/dev/null; then runs=1; fi
    if rest_read "$1"; then runs+=":$REST_WHY"; else runs+="-"; fi
    # Claude outlives its pane by a second or two, and looks like one outside
    # Tower until then: such a line is asked again.
    if [[ "$runs" == 0* && "$DONE_CARD_LINE" == "It runs outside"* ]]; then
        done_card_line_set "$1"
        runs+=":$DONE_CARD_LINE"
    fi
    DONE_KEY="__done_$1_$(session_done_at "$1")_${runs}__"
}

# Show dormant session info
show_dormant_info() {
    local session_id="$1"
    local name="${session_id#tower_}"

    clear
    echo ""
    echo "  ┌───────────────────────────────────────┐"
    echo "  │                                       │"
    echo "  │   Session: $name"
    echo "  │   Status: Dormant (not running)       │"
    echo "  │                                       │"
    echo "  │   r      Restore session              │"
    echo "  │   Enter  Restore and attach           │"
    echo "  │                                       │"
    echo "  └───────────────────────────────────────┘"
    echo ""

    # Load and show metadata if available
    if load_metadata "$session_id" 2>/dev/null; then
        echo "  Metadata:"
        [[ -n "$META_SESSION_NAME" ]] && echo "    Name: $META_SESSION_NAME"
        [[ -n "$META_CREATED_AT" ]] && echo "    Created: $META_CREATED_AT"
    fi
}

# Attach to session in default server using nested tmux
# Arguments:
#   $1 - session_id: Target session ID
# Note: Always attaches in input mode (no -r flag) for simplicity.
#       Pane focus determines whether user can interact.
attach_to_session() {
    local session_id="$1"

    info_log "Attaching to session: $session_id"

    # Direct attach to session server - tmux will update the screen
    # Session existence was already verified in main_loop
    if ! session_tmux attach-session -t "$session_id" 2>&1; then
        error_log "Failed to attach: $session_id"
        show_error "Failed to attach"
        return 1
    fi

    info_log "Detached from session: $session_id"
    return 0
}

# ============================================================================
# Main Loop
# ============================================================================

# Idle wait between view-state checks.
#
# Session switching itself is driven by the list pane's switch-client, which
# redirects this already-attached nested client instantly. This poll only
# needs to catch state the client can't push us: a selected session going
# dormant/restored, or the selection cleared. 0.1s keeps that responsive
# without busy-spinning (one stat + one has-session per idle tick).
wait_for_update() {
    sleep 0.1
}

main_loop() {
    info_log "Starting main view loop"

    # Track last attached session to avoid re-attaching to the same active session
    local last_attached=""
    # When the project card was last drawn (SECONDS); it refreshes every 2s
    # so a session count change shows while the cursor rests on the project.
    local last_card_at=-10

    while true; do
        # Get currently selected session
        local selected
        selected=$(get_nav_selected)

        if quick_cmd_view_run; then
            # The list's `:` history is showing a run: draw it instead of the
            # session. Redrawn every second while the run is still going.
            if [[ "$last_attached" != "__quick_cmd_${QUICK_CMD_VIEW_RUN}__" ]] || ((SECONDS - last_card_at >= 1)); then
                show_quick_cmd_card "$QUICK_CMD_VIEW_RUN"
                last_attached="__quick_cmd_${QUICK_CMD_VIEW_RUN}__"
                last_card_at=$SECONDS
            fi
        elif [[ -n "$selected" ]] && view_selection_moving; then
            # j/k is moving the cursor (#205): a card for the row, and no
            # attach until it rests. The list has detached the client.
            if [[ "$last_attached" != "__moving_${selected}__" ]]; then
                show_moving_card "$selected"
                last_attached="__moving_${selected}__"
            fi
        elif [[ -z "$selected" ]]; then
            # No selection - show placeholder
            if [[ "$last_attached" != "__placeholder__" ]]; then
                debug_log "No session selected, showing placeholder"
                show_placeholder
                last_attached="__placeholder__"
            fi
        elif [[ "$selected" == grp:* ]]; then
            if [[ "$last_attached" != "__group_${selected}__" ]] || ((SECONDS - last_card_at >= 2)); then
                show_group_card "${selected#grp:}"
                last_attached="__group_${selected}__"
                last_card_at=$SECONDS
            fi
        elif [[ "$selected" == dir:* || "$selected" == dir@* ]]; then
            # A project row is selected: no session to attach, show the card.
            # Not cached by last_attached alone — the session count changes
            # while the cursor rests here (a session added or deleted), so
            # redraw on a cadence rather than once.
            if [[ "$last_attached" != "__project_${selected}__" ]] || ((SECONDS - last_card_at >= 2)); then
                show_project_card "${selected#dir*:}"
                last_attached="__project_${selected}__"
                last_card_at=$SECONDS
            fi
        elif view_shows_done_card "$selected" ||
            { is_session_done "$selected" && has_metadata "$selected" &&
                ! session_tmux has-session -t "=$selected" 2>/dev/null; }; then
            # A done session, browsed from the list: its summary, not its
            # screen. Drawn once per selection; i/Enter moves the focus to
            # this pane, and the next poll attaches as for any session.
            # Looked at again every two seconds: while the cursor rests here
            # the session can be stopped, started, or its summary rewritten.
            if [[ "$last_attached" != "__done_${selected}_"* ]] || ((SECONDS - last_card_at >= 2)); then
                last_card_at=$SECONDS
                done_card_key_set "$selected"
                if [[ "$last_attached" != "$DONE_KEY" ]]; then
                    show_done_card "$selected"
                    last_attached="$DONE_KEY"
                fi
            fi
        elif ! session_tmux has-session -t "$selected" 2>/dev/null; then
            # Session doesn't exist in tmux - check if dormant
            if has_metadata "$selected"; then
                # Dormant session - show info, but DON'T set last_attached
                # This ensures we re-check on next poll (for restore detection)
                if [[ "$last_attached" != "__dormant_${selected}__" ]]; then
                    info_log "Session is dormant: $selected"
                    show_dormant_info "$selected"
                    last_attached="__dormant_${selected}__"
                fi
            else
                # No metadata - show placeholder
                if [[ "$last_attached" != "__placeholder__" ]]; then
                    debug_log "Session not found, showing placeholder"
                    show_placeholder
                    last_attached="__placeholder__"
                fi
            fi
        else
            # Session exists and is active - attach if different from last attached
            if [[ "$selected" != "$last_attached" ]]; then
                if ! attach_to_session "$selected"; then
                    error_log "Failed to attach to session: $selected"
                    show_error "Cannot attach to session"
                    sleep 0.5
                    last_attached=""
                else
                    # attach returns only once the client is gone (the
                    # Navigator moves it with switch-client, which does not
                    # return). Forget the attach so a still-selected session
                    # is attached again: the `:` history detaches the client
                    # and may be closed before this loop ever drew its card.
                    info_log "Returned from session attachment"
                    last_attached=""
                fi
            fi
        fi

        # Wait briefly before checking for selection changes again
        wait_for_update
    done
}

# ============================================================================
# Signal Handlers
# ============================================================================

# Cleanup on exit (placeholder for future cleanup needs)
cleanup() {
    debug_log "Navigator view pane cleanup"
}

# ============================================================================
# Main
# ============================================================================

# Only when run, not when sourced: tests load the drawing functions.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Combine traps: ERR for error handling, EXIT/INT/TERM for cleanup
    trap 'handle_script_error $LINENO' ERR
    nav_install_signal_traps cleanup navigator-view.sh
    main_loop
fi
