#!/usr/bin/env bash
# shellcheck shell=bash
# trust-dialog.sh - Claude's "do you trust this folder" dialog (#194)
#
# Claude Code asks once per folder before it reads anything there. Until the
# dialog is answered the first prompt is not sent, and Enter on its default
# choice ("No, exit") quits Claude. Since 2.1.336 the trust given to a parent
# folder stops at a git repository's root, so every repository under
# ~/working asks again even though ~/working itself is trusted.
#
# Tower answers the dialog itself, on screen, for folders inside the trusted
# roots, and leaves it for the person everywhere else. It does not write
# ~/.claude.json: every running Claude rewrites that file, and which entry
# Claude reads has changed between versions. Answered on screen, Claude
# records the trust itself.
#
# CLAUDE_TOWER_TRUST_DIRS: the trusted roots, separated by ":". Default
# ~/working. Empty: never answer the dialog.

# Is this screen text the trust dialog? Its choices are matched as whole
# lines, and its footer must be among the last lines: a resumed conversation
# that quotes the dialog must not be taken for it (the watcher presses keys).
pane_shows_trust_dialog() {
    local last
    # Nearly every screen asked is not the dialog: say so without a grep.
    [[ "$1" == *"Yes, I trust this folder"* ]] || return 1
    grep -qE '^[[:space:]]*(❯[[:space:]]*)?([0-9]\.[[:space:]]*)?Yes, I trust this folder( and its repository)?[[:space:]]*$' <<<"$1" || return 1
    # Into a variable, not `| grep -q`: under pipefail grep -q closing early
    # fails the pipeline at random.
    last=$(grep -v '^[[:space:]]*$' <<<"$1" | tail -n 3) || true
    # "enter to confirm" since 2.1.35x (#238).
    [[ "${last,,}" == *"enter to confirm"* ]]
}

# In a worktree the choice reads "… and its repository": the trust would reach
# the main checkout, which may lie outside the trusted roots. Never answered
# by Tower, only recognised, so the session shows as waiting (#238).
trust_dialog_reaches_repository() {
    [[ "$1" == *"Yes, I trust this folder and its repository"* ]]
}

# trust_dir_in_scope DIR - is DIR inside one of the trusted roots? Both sides
# are compared after resolving symlinks and "..", so ~/working/../.ssh and a
# link from ~/working to elsewhere do not count. "/" is never a root.
trust_dir_in_scope() {
    local real root rroot
    local roots_var="${CLAUDE_TOWER_TRUST_DIRS-$HOME/working}"
    local -a roots=()
    # Empty: trust nothing. Returned here, not by looping over an empty
    # array, which set -u rejects before bash 4.4.
    [[ -n "$roots_var" ]] || return 1
    real=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
    IFS=: read -r -a roots <<<"$roots_var"
    for root in "${roots[@]}"; do
        [[ -n "$root" ]] || continue
        rroot=$(cd -P -- "${root/#\~/$HOME}" 2>/dev/null && pwd -P) || continue
        [[ "$rroot" == / ]] && continue
        if [[ "$real" == "$rroot" || "$real" == "$rroot"/* ]]; then
            return 0
        fi
    done
    return 1
}

# Line numbers (1-based) of the cursor and of the "Yes" choice, from screen
# text: "<cursor> <yes>", either 0 when not found. The cursor is a ❯ on one
# of the dialog's two choice lines, not any line starting with ❯: the line
# the shell showed the claude command on stays above the dialog, and a zsh
# prompt starts it with the same ❯ (a live session kept pressing Down).
_trust_dialog_lines() {
    awk '
        /^[[:space:]]*❯[[:space:]]*([0-9]\.[[:space:]]*)?(No, exit|Yes, I trust this folder)[[:space:]]*$/ { cur = NR }
        /^[[:space:]]*(❯[[:space:]]*)?([0-9]\.[[:space:]]*)?Yes, I trust this folder[[:space:]]*$/ && !yes { yes = NR }
        END { printf "%d %d\n", cur, yes }
    ' <<<"$1"
}

_trust_capture() {
    session_tmux capture-pane -p -t "=${1}:^" 2>/dev/null
}

# accept_trust_dialog SESSION - move the cursor to "Yes, I trust this folder"
# and press Enter, once. Enter on "No, exit" quits Claude, and an Enter that
# lands after the dialog closes answers whatever Claude shows next, so:
# every arrow key waits for the cursor to move before the next is sent,
# Enter is sent only when two captures in a row show the cursor on "Yes",
# and after Enter nothing more is sent. Returns 0 once the dialog is gone.
accept_trust_dialog() {
    local session_id="$1" text cur yes last="" i key
    for ((i = 0; i < 40; i++)); do
        text=$(_trust_capture "$session_id") || return 1
        pane_shows_trust_dialog "$text" || return 0
        read -r cur yes < <(_trust_dialog_lines "$text")
        if ((cur == 0 || yes == 0)); then
            last=""
        elif ((cur == yes)); then
            if [[ "$last" == "$cur" ]]; then
                session_tmux send-keys -t "=${session_id}:^" Enter || return 1
                break
            fi
            last=$cur
        else
            last=""
            key=Down
            ((cur > yes)) && key=Up
            session_tmux send-keys -t "=${session_id}:^" "$key" || return 1
            _trust_wait_cursor_move "$session_id" "$cur"
            continue
        fi
        sleep 0.2
    done
    # Enter sent (or gave up): only watch the dialog go.
    for ((i = 0; i < 25; i++)); do
        text=$(_trust_capture "$session_id") || return 1
        pane_shows_trust_dialog "$text" || return 0
        sleep 0.2
    done
    return 1
}

# Wait (up to 2 s) until the cursor is no longer on line FROM.
_trust_wait_cursor_move() {
    local session_id="$1" from="$2" text cur yes i
    for ((i = 0; i < 20; i++)); do
        sleep 0.1
        text=$(_trust_capture "$session_id") || return 1
        read -r cur yes < <(_trust_dialog_lines "$text")
        ((cur != from)) && return 0
    done
    return 1
}

# watch_trust_dialog SESSION DIR - for up to TOWER_TRUST_WATCH_SECS (30)
# after a launch, answer the trust dialog if it shows and DIR is in scope.
# Stops early once the dialog has been handled, or once Claude writes to its
# transcript after the launch (it is past the dialog). A resumed session's
# transcript exists from the start, so its age, not its existence, counts.
# Returns 1 when the dialog was left on screen for the person (DIR out of
# scope, or it would not go away).
#
# After a profile switch it answers the account dialog too (account-dialog.sh).
# That one comes up once the conversation is loaded, when the transcript has
# been written to already, so the transcript does not end this watch.
watch_trust_dialog() {
    local session_id="$1" dir="$2" text jsonl mtime moving="" copying=""
    local started
    started=$(date +%s)
    local deadline=$((SECONDS + ${TOWER_TRUST_WATCH_SECS:-30}))
    if profile_move_take "$session_id"; then
        moving=$PROFILE_MOVE_KIND
        deadline=$((SECONDS + ${TOWER_MOVE_WATCH_SECS:-60}))
    fi
    while ((SECONDS < deadline)); do
        session_tmux has-session -t "=${session_id}" 2>/dev/null || return 0
        if [[ -z "$moving" ]] && jsonl=$(find_session_jsonl "$(live_claude_id "$session_id")" 2>/dev/null); then
            mtime=$(stat -c %Y "$jsonl" 2>/dev/null || stat -f %m "$jsonl" 2>/dev/null) || mtime=0
            ((mtime > started)) && return 0
        fi
        text=$(_trust_capture "$session_id") || text=""
        if pane_shows_trust_dialog "$text"; then
            if ! trust_dir_in_scope "$dir" || trust_dialog_reaches_repository "$text"; then
                _log_to_file "INFO" "trust dialog left for the person: $session_id ($dir: outside CLAUDE_TOWER_TRUST_DIRS, or the trust would reach its repository)"
                return 1
            fi
            if accept_trust_dialog "$session_id"; then
                _log_to_file "INFO" "trust dialog answered: $session_id ($dir)"
                [[ -n "$moving" ]] || return 0
                continue
            fi
            _log_to_file "WARN" "trust dialog would not close: $session_id ($dir)"
            return 1
        fi
        if [[ -n "$moving" ]] && account_dialog_set "$text"; then
            local which=$ACCOUNT_DIALOG
            # The second question only after Tower answered the first.
            if [[ "$which" == choose ]] && ! _account_dialog_offers "$text" "$moving" ||
                [[ "$which" == confirm && -z "$copying" ]] ||
                ! account_dialog_step "$session_id" "$text"; then
                _log_to_file "WARN" "account dialog left for the person: $session_id ($which)"
                return 1
            fi
            _log_to_file "INFO" "account dialog answered after a switch: $session_id ($which)"
            if [[ "$which" == confirm ]]; then
                _account_note_copy_id "$session_id" "$copying"
                return 0
            fi
            build_live_id_map
            copying=$(live_claude_id "$session_id")
            continue
        fi
        sleep 0.3
    done
    return 0
}

# await_first_prompt SESSION DIR [SECS] - after `tower open` with a prompt:
# wait until Claude has taken the prompt (its transcript exists), the trust
# dialog is left on screen, or SECS (default TOWER_OPEN_WAIT_SECS, 45) pass;
# 45 stays under the MCP server's 60-second limit on one tower call.
# Prints one of: delivered / needs_approval / timeout.
await_first_prompt() {
    local session_id="$1" dir="$2" text
    local deadline=$((SECONDS + ${3:-${TOWER_OPEN_WAIT_SECS:-45}}))
    local dialog_since=""
    while ((SECONDS < deadline)); do
        if find_session_jsonl "${session_id#tower_}" >/dev/null 2>&1; then
            echo delivered
            return 0
        fi
        text=$(session_tmux capture-pane -p -t "=${session_id}:^" 2>/dev/null) || text=""
        if pane_shows_trust_dialog "$text"; then
            if ! trust_dir_in_scope "$dir" || trust_dialog_reaches_repository "$text"; then
                echo needs_approval
                return 0
            fi
            # In scope, the watcher answers within a second or two; a dialog
            # still there after that is waiting for the person.
            [[ -n "$dialog_since" ]] || dialog_since=$SECONDS
            if ((SECONDS - dialog_since >= ${TOWER_TRUST_GRACE_SECS:-15})); then
                echo needs_approval
                return 0
            fi
        else
            dialog_since=""
        fi
        sleep 0.3
    done
    echo timeout
}
