#!/usr/bin/env bash
# shellcheck shell=bash
# nav-actions.sh - What a key actually does: open, add, copy, delete, switch, quit.
#
# Owns the handlers that change the world (sessions, panes, modes), as
# opposed to the loop that reads the key or the code that draws the result.

# ============================================================================
# Actions
# ============================================================================

# Set while the person is inside the view pane (i/Enter until they come
# back). Only then does a session's output count as read (#141): a cursor
# that merely rests on a row while scrolling past must not clear its •.
# A plain global, not the focus file: the rebuild subshell inherits it, and
# the key loop reads it without a fork.
NAV_IN_VIEW=""

# Focus on view pane (enables input to selected session)
# Simply moves tmux pane focus - no mode switching needed since view always attaches in input mode
focus_view() {
    set_nav_focus "view"
    # The person is about to type into the view: attach it now rather than
    # after the cursor's settle time (#205).
    nav_mark_moved 0
    nav_tmux select-pane -t "$TOWER_NAV_SESSION:0.1"
    NAV_IN_VIEW=1
    # Only a live session is shown in the view; a ◇ or dormant row only
    # gets a card there, so entering it has read nothing.
    local selected
    selected=$(get_nav_selected)
    if session_tmux has-session -t "$selected" 2>/dev/null; then
        _mark_seen_now "$selected"
        clear_session_new "$selected"
    fi
    return 0
}

# mark_session_seen from the key loop's own process. LIVE_ID_MAP here is as
# old as the Navigator's first build: after a /clear it still names the
# launch transcript, and marking from it would wind the seen epoch back
# behind what the rebuilds wrote, bringing the • back on its own. Without
# the map, live_claude_id reads the id the latest rebuild recorded.
_mark_seen_now() {
    local LIVE_ID_MAP=""
    mark_session_seen "$1"
}

# Is the person still in the view pane? It has to be the active pane of a
# Navigator someone is attached to: a detached Navigator shows nobody the
# output, so it must not keep reading it on their behalf.
_nav_view_in_use() {
    local s
    s=$(nav_tmux display-message -p -t "$TOWER_NAV_SESSION:0.1" \
        '#{pane_active}:#{session_attached}' 2>/dev/null) || return 1
    [[ "${s%%:*}" == 1 && "${s#*:}" != 0 ]]
}

# The person came back from the view pane (a key reached the list, or the
# view lost focus). What it showed up to now has been read.
_leave_view() {
    NAV_IN_VIEW=""
    set_nav_focus "list"
    _mark_seen_now "$(get_nav_selected)"
    return 0
}

# Where an interactive sub-flow's stderr goes. The list pane's own stderr is
# a log file (nav_pane_command), and session-add.sh talks to the person on
# stderr: prompts, the numbered picker, "Create? [y/N]", handle_error text,
# git worktree output. Without this they land in the log and the pane stays
# blank while it waits for input (#23 by another route). Tests, which have
# no controlling terminal, keep stderr where bats can capture it. Callers
# use `2>>`: on Linux `>/dev/stderr` reopens fd 2's file with O_TRUNC, which
# would wipe the log this is meant to spare.
_subflow_tty() {
    if { : </dev/tty; } 2>/dev/null; then
        echo /dev/tty
    else
        echo /dev/stderr
    fi
}

# Where `a` offers to start a new session: the project of the row under the
# cursor (a project row's own dir, a session row's dir), else the caller's
# cwd. This is what used to need A: the cursor already says which project.
_add_default_dir() {
    local selected dir=""
    selected=$(get_nav_selected)
    if _row_is_project "$selected"; then
        dir=$(_row_project_dir "$selected")
    elif [[ -n "$selected" ]] && ! _row_is_group "$selected"; then
        # The session's own dir: a worktree row offers the worktree (#154).
        dir=$(_session_cwd "$selected" 2>/dev/null) || dir=""
    fi
    if [[ -z "$dir" || ! -d "$dir" ]]; then
        dir=$(get_caller_cwd)
    fi
    printf '%s\n' "$dir"
}

# Unified add/new flow (session-add.sh). Runs interactively in this pane;
# fzf draws on the tty, the chosen tower_<id> comes back on stdout. $1 is the
# cursor's row: in the group view the session joins that row's group.
add_session_inline() {
    clear
    local new_id
    _row_group_args "${1:-0}"
    new_id=$(TOWER_ADD_DEFAULT_DIR="$(_add_default_dir)" "$SCRIPT_DIR/session-add.sh" --print-id ${NAV_GROUP_ARGS[@]+"${NAV_GROUP_ARGS[@]}"} 2>>"$(_subflow_tty)") || {
        return 0  # cancelled or failed; messages already shown
    }
    if [[ -n "$new_id" ]]; then
        set_nav_selected "$new_id"
        signal_view_update
        # Seat the row now: without it the list has no entry for the session
        # the user just made, so it stays invisible until the next rebuild and
        # the selection lookup cannot find it.
        # No dir here: the caller cwd was only the picker's default and the
        # user may have chosen elsewhere; the seat resolves the real one.
        _remember_session_row "$new_id" "" || true
    fi
}

# ----------------------------------------------------------------------------
# Project rows (value/002-project-rows)
# ----------------------------------------------------------------------------

# One line under the list, held long enough to read, for a key that does not
# apply where the cursor is. The next frame paints over it.
_nav_hint() {
    echo ""
    echo "  ${NAV_C_DIM}$1${NAV_C_NORMAL}"
    sleep 0.8
}

# Whether project dir $1 can take a new session; the hint says why not.
_project_dir_usable() {
    local dir="$1"
    if [[ -z "$dir" ]]; then
        _nav_hint "No directory known for this group"
        return 1
    fi
    if [[ ! -d "$dir" ]]; then
        _nav_hint "Directory not found: $dir (D removes it from the list)"
        return 1
    fi
    return 0
}

# Start a new session in project dir $1 (Enter on a project row); returns 0
# even on failure (the hint reports it). No clear (#113): the list stays up,
# and since the id is chosen here the "creating…" row is already the
# session's own row in its final seat — ◐ + id once it runs, then title.
#
# $2, optional: a file holding Claude's first prompt (value/007). With it
# the start is detached — the key loop does not wait for the pane's shell
# or for Claude, which runs the prompt on its own — and the selection stays
# on the project row, so another instruction can follow at once. Without
# it the person is about to type into the session, so it is selected.
# NAV_GROUP_ARGS (_row_group_args) says which group it joins.
new_session_in_project() {
    local dir="$1" prompt_tmp="${2:-}" uuid new_id err rc=0
    local -a extra=()
    if ! _project_dir_usable "$dir"; then
        [[ -n "$prompt_tmp" ]] && rm -f "$prompt_tmp"
        return 0
    fi
    extra=(${NAV_GROUP_ARGS[@]+"${NAV_GROUP_ARGS[@]}"})
    [[ -n "$prompt_tmp" ]] && extra+=(--prompt-file "$prompt_tmp")
    [[ -n "$NAV_NEWP_PROFILE" ]] && extra+=(--profile "$NAV_NEWP_PROFILE")
    uuid=$(generate_uuid 2>/dev/null) || { _nav_hint "Could not generate a session id"; return 0; }
    new_id="tower_${uuid}"
    [[ "${extra[0]:-}" == --group ]] && NAV_PENDING_GROUP["$new_id"]="${extra[1]}"
    _remember_session_row "$new_id" "$dir" || true
    # The highlight goes where the selection will be: the new row without a
    # prompt, the project row (unchanged) with one.
    if [[ -n "$prompt_tmp" ]]; then
        _mark_session_creating "$new_id" && render_list "$(get_selection_index)"
    else
        _mark_session_creating "$new_id" && render_list "$NAV_MARKED_INDEX"
    fi
    # Its stderr goes to the log, not the screen; the last line is the reason.
    err=$(TOWER_QUIET_ERRORS=1 TOWER_START_DETACH="${prompt_tmp:+1}" \
        "$SCRIPT_DIR/session-add.sh" --fork-dir "$dir" --id "$uuid" --print-id ${extra[@]+"${extra[@]}"} \
        2>&1 >/dev/null </dev/null) || rc=$?
    unset "NAV_PENDING_GROUP[$new_id]"
    [[ -n "$err" ]] && printf '%s\n' "$err" >&2
    if ((rc != 0)); then
        [[ -n "$prompt_tmp" ]] && rm -f "$prompt_tmp"
        _forget_session_row "$new_id" || true
        render_list "$(get_selection_index)"
        err=$(_strip_ansi_str "$(grep -v '^[[:space:]]*$' <<<"$err" | tail -n 1)")
        _nav_hint "✗ Could not start a session: ${err#Error: }"
        return 0
    fi
    if [[ -z "$prompt_tmp" ]]; then
        set_nav_selected "$new_id"
        signal_view_update
    fi
    _mark_session_starting "$new_id" || true
    return 0
}

# D on a project row: remove the project from the list, only when it has no
# session left. Returns 0 when the row was removed, 1 otherwise.
remove_project_row() {
    local dir="$1" n reg
    # Rows on screen are what the person sees; the registry count also
    # includes dead/lost sessions (listed under "unrecoverable", with no
    # group), which `tower project rm` counts too — the two must agree.
    n=$(_project_member_count "$dir")
    reg=$(project_session_count "$dir")
    ((reg > n)) && n=$reg
    if ((n > 0)); then
        _nav_hint "$n session(s) here — delete them first"
        return 1
    fi
    local term_height dname
    term_height=$(_term_lines)
    dname="${dir%/}"
    dname="${dname##*/}"
    tput cup "$((term_height - 5))" 0 2>/dev/null || true
    echo -e "${NAV_C_HEADER}┌─ Remove Project ────────┐${NAV_C_NORMAL}"
    echo -e "│ Project: ${NAV_C_ACCENT}${dname}${NAV_C_NORMAL}"
    echo -e "│ ${NAV_C_DIM}(the directory is untouched)${NAV_C_NORMAL}"
    printf "│ Remove from list? [y/n]: "
    local confirm=""
    if ! read -rsn1 -t 10 confirm || [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
        echo ""
        echo -e "│ ${NAV_C_DIM}Cancelled${NAV_C_NORMAL}"
        echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
        sleep 0.4
        return 1
    fi
    echo ""
    echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
    unregister_project "$dir" 2>/dev/null || true
    _forget_project_row "$dir" || true
    return 0
}

# Keys pressed while the cursor is on a project row. $1 key, $2 dir,
# $3 current index. Only Enter and D mean something else on a project row
# (value/003-nav-keys): every other key means what it means anywhere.
# Returns 0 when the key was consumed (NAV_NEW_INDEX holds the cursor), 1
# when the ordinary handler should run.
handle_project_key() {
    local key="$1" dir="$2" index="$3" group=""
    NAV_NEW_INDEX="$index"
    case "$key" in
        '')
            # The instruction comes first (value/007): Enter opens a prompt,
            # and only what is typed there starts the session.
            _project_dir_usable "$dir" || return 0
            _row_group_args "$index"
            [[ "${NAV_GROUP_ARGS[0]:-}" == --group ]] && group="${TOWER_GROUP_NAME[${NAV_GROUP_ARGS[1]}]:-}"
            # The profile the session would start with (group default, then
            # the whole-Tower default, then claude); Ctrl-P cycles from there.
            local gid=""
            [[ "${NAV_GROUP_ARGS[0]:-}" == --group ]] && gid="${NAV_GROUP_ARGS[1]}"
            NAV_NEWP_PROFILE=$(profile_resolve_new "" "$gid" 0)
            profile_names_set # the prompt offers ^P only when there is a choice
            new_session_prompt "$index" "$dir" "$group" || return 0
            new_session_in_project "$dir" "$NAV_NEWP_FILE"
            _return_from_subflow
            _settle_after_change "$(get_selection_index)" >/dev/null
            ;;
        D)
            if remove_project_row "$dir"; then
                _settle_after_change "$index" >/dev/null
            fi
            _return_from_subflow
            ;;
        *)
            return 1
            ;;
    esac
    return 0
}

_nav_hint_stopping() { _nav_hint "One moment: Tower is stopping it or sending to it"; }

# Enter on a session row: open it. A dormant one is resumed first, so one
# key covers "type into this session" whatever state the row is in. A row
# Tower cannot resume (◇ running elsewhere, not registered) just gets the
# focus, as before. A resume that fails leaves the focus in the list, with
# its reason on screen. NAV_OPEN_RESUMED says whether a resume was tried.
NAV_OPEN_RESUMED=""
open_selected() {
    local selected shown="${1:-}"
    NAV_OPEN_RESUMED=""
    selected=$(get_nav_selected)
    [[ -n "$selected" ]] || return 0
    # A resume starts claude, so it only runs on the row the person sees: a
    # stale list loop can leave the selected file naming another row.
    if [[ -n "$shown" && "$shown" != "$selected" ]]; then
        focus_view
        return 0
    fi
    session_open_begin "$selected" _nav_hint_stopping
    if ! session_tmux has-session -t "$selected" 2>/dev/null &&
        has_metadata "$selected" &&
        [[ "$(get_display_state "$selected")" != "external" ]]; then
        NAV_OPEN_RESUMED=1
        restore_selected || return 0
    fi
    focus_view
}

# c: copy the selected session — a new Tower session in the same directory
# that resumes this conversation under a new id (session-copy.sh). Refuses,
# with the reason under the list, where there is nothing Tower can copy.
copy_selected() {
    local selected new_id
    selected=$(get_nav_selected)
    [[ -n "$selected" ]] || return 0
    if _row_is_project "$selected"; then
        _nav_hint "Project row: c copies a session — move to one of its sessions"
        return 0
    fi
    if ! has_metadata "$selected"; then
        _nav_hint "Not a Tower session — nothing to copy"
        return 0
    fi
    if [[ "$(get_display_state "$selected")" == "external" ]]; then
        _nav_hint "Running outside Tower (◇) — copy it from its own terminal"
        return 0
    fi
    if ! find_session_jsonl "$(live_claude_id "$selected")" >/dev/null; then
        _nav_hint "No conversation transcript yet — nothing to copy"
        return 0
    fi
    new_id=$("$SCRIPT_DIR/session-copy.sh" "$selected" --print-id 2>>"$(_subflow_tty)") || {
        _nav_hint "Copy failed"
        return 0
    }
    if [[ -n "$new_id" ]]; then
        set_nav_selected "$new_id"
        signal_view_update
        _remember_session_row "$new_id" "" || true
        if group_led_set "$selected"; then
            NAV_FOOT_MSG="Copied into the same group — the conductor stays the same"
        fi
    fi
    return 0
}

# Working directory of the caller pane (default dir for new sessions)
get_caller_cwd() {
    local caller cwd=""
    caller=$(get_nav_caller)
    if [[ -n "$caller" ]]; then
        cwd=$(session_tmux display-message -t "$caller" -p '#{pane_current_path}' 2>/dev/null) ||
            cwd=$(TMUX= tmux display-message -t "$caller" -p '#{pane_current_path}' 2>/dev/null) ||
            cwd=""
    fi
    echo "${cwd:-$HOME}"
}

# Ask whether to delete the selected session. Prompt only — no deletion
# happens here, so the caller can mark the row as deleting and repaint before
# committing to it. 0 = go ahead, 1 = cancelled (declined or timed out).
confirm_delete_selected() {
    local selected="$1"
    local name="${selected#tower_}"
    local term_height leads=0
    local -a loses=()
    term_height=$(_term_lines)
    groups_load
    if group_led_set "$selected"; then leads=1; fi
    # Of what keeps a done session running, what deleting it would lose. The
    # note outlives a session that ended by itself.
    if rest_read "$selected" && session_tmux has-session -t "=$selected" 2>/dev/null; then
        case "$REST_WHY" in
            *question* | *"not sent"* | *"background task"* | *"scheduled prompt"* | *"another pane"*)
                mapfile -t loses < <(printf 'Still running: %s\n' "$REST_WHY" | fold -s -w "$(($(_term_cols) - 3))")
                ;;
        esac
    fi

    # Move cursor to bottom of list area and show confirmation UI
    tput cup "$((term_height - 5 - leads - ${#loses[@]}))" 0 2>/dev/null || true
    echo -e "${NAV_C_HEADER}┌─ Delete Session ────────┐${NAV_C_NORMAL}"
    echo -e "│ Session: ${NAV_C_ACCENT}${name}${NAV_C_NORMAL}"
    if ((leads)); then
        printf '│ Conductor of %s (the group stays)\n' "${TOWER_GROUP_NAME[$GROUP_LED]}"
    fi
    if ((${#loses[@]})); then printf '│ %s\n' "${loses[@]}"; fi
    printf "│ Confirm? [y/n]: "

    local confirm=""
    if ! read -rsn1 -t 10 confirm; then
        echo ""
        echo -e "│ ${NAV_C_DIM}Cancelled (timeout)${NAV_C_NORMAL}"
        echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
        sleep 0.5
        return 1
    fi
    echo ""

    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
        # Close the box here too: the caller repaints the list next, and
        # leaving the frame open would strand a dangling edge on screen for
        # anyone whose terminal draws it before the repaint lands.
        echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
        return 0
    fi
    echo -e "│ ${NAV_C_DIM}Cancelled${NAV_C_NORMAL}"
    echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
    return 1
}

# Run the delete for an already-confirmed session, reporting the outcome in a
# box of its own.
#
# It draws its own box rather than closing the confirmation one, because the
# caller repaints the list in between (to show the row as deleting) and that
# repaint runs over whatever the confirmation left on screen. Positioning from
# scratch here is what keeps the result legible either way.
execute_delete() {
    local selected="$1"
    local term_height
    term_height=$(_term_lines)
    tput cup "$((term_height - 3))" 0 2>/dev/null || true
    if TOWER_QUIET_ERRORS=1 "$SCRIPT_DIR/session-delete.sh" "$selected" --force 2>/dev/null; then
        echo -e "${NAV_C_HEADER}┌─────────────────────────┐${NAV_C_NORMAL}"
        echo -e "│ ${NAV_C_ACCENT}✓${NAV_C_NORMAL} Deleted"
        echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
        # No pause on the success path — the row vanishing from the list is
        # the confirmation. Waiting only delays the next keystroke.
        return 0
    fi
    # Hold this one: a failure the user misses leaves them thinking the
    # session went away when it did not.
    echo -e "${NAV_C_HEADER}┌─────────────────────────┐${NAV_C_NORMAL}"
    echo -e "│ ${NAV_C_ERROR}✗${NAV_C_NORMAL} Delete failed"
    echo -e "${NAV_C_HEADER}└─────────────────────────┘${NAV_C_NORMAL}"
    sleep 0.8
    return 1
}

# Confirm and delete in one step, for callers with no list to mark up.
delete_selected() {
    local selected
    selected=$(get_nav_selected)
    [[ -n "$selected" ]] || return 1
    confirm_delete_selected "$selected" || return 1
    execute_delete "$selected"
}

# Restore selected session (idempotent)
# - dormant → restore
# - active → do nothing (already active)
# - no metadata → do nothing (can't restore)
restore_selected() {
    local selected
    selected=$(get_nav_selected)

    if [[ -z "$selected" ]]; then
        return 0
    fi

    # Check if session already exists (active) on session server
    if session_tmux has-session -t "$selected" 2>/dev/null; then
        # Already active - idempotent success
        echo ""
        echo "  ${NAV_C_DIM}Already active${NAV_C_NORMAL}"
        sleep 0.3
        return 0
    fi

    # Check if metadata exists (can restore)
    if ! has_metadata "$selected"; then
        # No metadata - can't restore
        echo ""
        echo "  ${NAV_C_DIM}Not registered — press a to add${NAV_C_NORMAL}"
        sleep 0.3
        return 0
    fi

    # Already running outside Tower's tmux: resuming would open a second
    # copy of a live session.
    if [[ "$(get_display_state "$selected")" == "external" ]]; then
        echo ""
        echo "  ${NAV_C_DIM}Running outside Tower (◇) — use its own terminal${NAV_C_NORMAL}"
        sleep 0.5
        return 0
    fi

    # Dormant - restore it
    echo ""
    echo "  ${NAV_C_ACCENT}Restoring...${NAV_C_NORMAL}"

    if "$SCRIPT_DIR/session-restore.sh" "$selected" 2>/dev/null; then
        echo "  ${NAV_C_ACCENT}✓${NAV_C_NORMAL} Restored: ${selected#tower_}"
        signal_view_update
        # Show it as starting straight away rather than leaving the row at ○
        # until the rebuild lands: every other action answers immediately, and
        # a restore that looks inert is the one most likely to be pressed
        # twice. No pause — the mark is the confirmation.
        _mark_session_starting "$selected" || true
        return 0
    fi
    echo "  ${NAV_C_ERROR}✗${NAV_C_NORMAL} Failed to restore"
    sleep 0.8
    return 1
}

# Hand the terminal over to the full-screen Tile view.
#
# The view runs as a window on the session server, and we detach the
# Navigator so the user lands on it. Both halves must name the SAME session:
# `new-window` with no target goes to whatever session the server currently
# considers current, while the attach used to pick `list-sessions | head -1`.
# Those are different sessions as soon as more than one exists, so the user
# was detached onto a session that had no view window in it — the view had
# been created, just not where they were sent. That is the "tile mode does
# nothing" report.
_switch_to_view() {
    local window="$1" script="$2"
    local target
    target=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null | head -1 || echo "")
    if [[ -z "$target" ]]; then
        handle_info "No sessions to show"
        return 0
    fi
    # -t pins the window to the session we are about to attach to. -e hands
    # the view this Navigator's effective settings: a new-window process gets
    # the SERVER's environment, not ours, so a Navigator running with
    # overridden sockets or state dir (tests, a second Tower) would otherwise
    # launch a view that reads and writes the default, live ones.
    if ! session_tmux new-window -t "$target" -n "$window" \
        -e "CLAUDE_TOWER_NAV_SOCKET=$TOWER_NAV_SOCKET" \
        -e "CLAUDE_TOWER_SESSION_SOCKET=$TOWER_SESSION_SOCKET" \
        -e "CLAUDE_TOWER_NAV_STATE_DIR=$TOWER_NAV_STATE_DIR" \
        -e "CLAUDE_TOWER_METADATA_DIR=$TOWER_METADATA_DIR" \
        -e "CLAUDE_PROJECTS_DIR=$CLAUDE_PROJECTS_DIR" \
        "$script" 2>/dev/null; then
        handle_error "Could not open $window"
        return 1
    fi
    nav_tmux detach-client -E "TMUX= tmux -L '$TOWER_SESSION_SOCKET' attach-session -t '$target'"
}

switch_to_tile() {
    info_log "Switching to Tile mode"
    _switch_to_view "tower-tile" "$SCRIPT_DIR/tile.sh"
}

# Quit Navigator
# Returns to the caller session or any available session on default server
quit_navigator() {
    local caller
    caller=$(get_nav_caller)

    info_log "Quitting Navigator, returning to caller: ${caller:-<none>}"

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

    if [[ -n "$target_session" ]]; then
        # Use detach-client -E to seamlessly return to appropriate server
        if [[ -n "$target_socket" ]]; then
            nav_tmux detach-client -E "TMUX= tmux -L '$target_socket' attach-session -t '$target_session'"
        else
            nav_tmux detach-client -E "TMUX= tmux attach-session -t '$target_session'"
        fi
    else
        # No sessions available, just exit
        nav_tmux detach-client
    fi
}
