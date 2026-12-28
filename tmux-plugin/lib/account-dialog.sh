#!/usr/bin/env bash
# shellcheck shell=bash
# account-dialog.sh - Claude's "This session belongs to another account" (#264)
#
# Claude Code notes in a transcript which login or API key it was started
# with. Resumed with another one, it stops at a dialog whose default is to
# exit; the other choice copies the conversation to the account in use, under
# a new session id, after asking once more ("Continue" / "Go Back").
#
# A profile switch always meets that dialog. Tower answers it only then: the
# switch leaves a one-time mark, the watcher of the next launch takes it, and
# only a dialog that names the kind of credential the switch chose is
# answered. Any other appearance (the person signed in to another account)
# is left on screen for them.

# What the switch was made to, written by profile_move_mark.
_profile_move_file() { printf '%s/%s.moving\n' "$TOWER_PROFILE_META_DIR" "$1"; }

# "key" or "login": how a claude started with profile $1 signs in, into
# PROFILE_KIND. "?" when the definition cannot be used any more.
PROFILE_KIND=""
_profile_kind_set() {
    PROFILE_KIND="?"
    profile_load "$1" || return 0
    PROFILE_KIND=login
    if _profile_has_var ANTHROPIC_AUTH_TOKEN || _profile_has_var ANTHROPIC_API_KEY; then
        PROFILE_KIND=key
    fi
}

# profile_move_mark SESSION FROM TO - note that SESSION was switched from
# profile FROM to TO. Only a change between a login and a key brings up the
# dialog; without one there is no mark, or it would answer the dialog a later
# sign-in to another account brings up. The mark holds the two kinds, never a
# value. One left by an earlier switch that has not been started yet says
# where the conversation really stands.
profile_move_mark() {
    local f from to old="" rest=""
    f=$(_profile_move_file "$1")
    _profile_kind_set "$2"
    from=$PROFILE_KIND
    _profile_kind_set "$3"
    to=$PROFILE_KIND
    [[ -f "$f" ]] && { read -r old rest <"$f" || true; } 2>/dev/null
    [[ -n "$old" ]] && from=$old
    if [[ "$from" == "$to" ]]; then
        rm -f "$f" 2>/dev/null
    else
        printf '%s %s\n' "$from" "$to" >"$f" 2>/dev/null
    fi
    return 0
}

profile_move_clear() { rm -f "$(_profile_move_file "$1")" 2>/dev/null || true; }

# Take the mark: PROFILE_MOVE_KIND is the kind switched to, "key" or "login",
# or "" (no switch).
PROFILE_MOVE_KIND=""
profile_move_take() {
    local f from=""
    PROFILE_MOVE_KIND=""
    f=$(_profile_move_file "$1")
    [[ -f "$f" ]] || return 1
    { read -r from PROFILE_MOVE_KIND <"$f" || true; } 2>/dev/null
    rm -f "$f" 2>/dev/null
    [[ "$PROFILE_MOVE_KIND" == key || "$PROFILE_MOVE_KIND" == login ]] && return 0
    PROFILE_MOVE_KIND=""
    return 1
}

# Which of the two dialogs is on this screen, into ACCOUNT_DIALOG: "choose",
# "confirm" or "". Like the trust dialog, it wants whole choice lines and the
# footer at the bottom, so a conversation quoting it is not taken for it.
ACCOUNT_DIALOG=""
account_dialog_set() {
    local last title
    ACCOUNT_DIALOG=""
    [[ "$1" == *"This session belongs to another account"* || "$1" == *"Copy this session to "* ]] || return 1
    last=$(grep -v '^[[:space:]]*$' <<<"$1" | tail -n 3) || true
    [[ "${last,,}" == *"enter to confirm"* ]] || return 1
    # The dialog drawn last: the first one's lines can stay above the second.
    title=$(grep -oE '^[[:space:]]*(This session belongs to another account[[:space:]]*$|Copy this session to .)' <<<"$1" | tail -n 1) || true
    if [[ "$title" == *"Copy this session to "* ]]; then
        grep -qE '^[[:space:]]*(❯[[:space:]]*)?Go Back[[:space:]]*$' <<<"$1" || return 1
        ACCOUNT_DIALOG=confirm
    elif [[ "$title" == *"belongs to another account"* ]]; then
        grep -qE '^[[:space:]]*(❯[[:space:]]*)?Exit Claude Code[[:space:]]*$' <<<"$1" || return 1
        ACCOUNT_DIALOG=choose
    else
        return 1
    fi
}

pane_shows_account_dialog() { account_dialog_set "$1"; }

# Does the "choose" dialog offer the credential the switch chose ($2: key or
# login)? Its "Using" line names an API key, or the login's mail address.
_account_dialog_offers() {
    local using
    using=$(grep -E '^[[:space:]]*Using[[:space:]]+[^[:space:]]' <<<"$1" | tail -n 1) || true
    [[ -n "$using" ]] || return 1
    if [[ "$using" == *"API key"* ]]; then [[ "$2" == key ]]; else [[ "$2" == login ]]; fi
}

# "<cursor> <wanted>" line numbers in the dialog $2, as _trust_dialog_lines.
# The last match counts, for the same reason as the title.
_account_dialog_lines() {
    local want='Copy to .*' other='Exit Claude Code'
    [[ "$2" == confirm ]] && want='Continue' other='Go Back'
    awk -v want="^[[:space:]]*(❯[[:space:]]*)?($want)[[:space:]]*$" \
        -v cursor="^[[:space:]]*❯[[:space:]]*($want|$other)[[:space:]]*$" '
        $0 ~ cursor { cur = NR }
        $0 ~ want { w = NR }
        END { printf "%d %d\n", cur, w }
    ' <<<"$1"
}

# Wait (up to 10 s: a long conversation is still being drawn) until the cursor
# has left line FROM.
_account_wait_cursor_move() {
    local session_id="$1" which="$2" from="$3" text cur _want i
    for ((i = 0; i < 100; i++)); do
        sleep 0.1
        text=$(_trust_capture "$session_id") || return 1
        read -r cur _want < <(_account_dialog_lines "$text" "$which")
        ((cur != from)) && return 0
    done
    return 1
}

# The copy runs under a new id. Record it (build_live_id_map does) as soon as
# claude has written it, for up to 20 s: put to sleep before that, the row
# would resume the original, which the new account cannot continue.
_account_note_copy_id() {
    local session_id="$1" before="$2" i
    for ((i = 0; i < 40; i++)); do
        build_live_id_map
        [[ "$(live_claude_id "$session_id")" != "$before" ]] && return 0
        sleep 0.5
    done
    _log_to_file "WARN" "no new conversation id seen after the copy: $session_id"
    return 1
}

# account_dialog_step SESSION TEXT - answer the dialog TEXT shows, one key at
# a time and Enter once, as accept_trust_dialog does. 0 when it is gone.
account_dialog_step() {
    local session_id="$1" text="$2" which cur want last="" i key
    account_dialog_set "$text" || return 0
    which=$ACCOUNT_DIALOG
    for ((i = 0; i < 40; i++)); do
        read -r cur want < <(_account_dialog_lines "$text" "$which")
        if ((cur == 0 || want == 0)); then
            last=""
        elif ((cur == want)); then
            if [[ "$last" == "$cur" ]]; then
                session_tmux send-keys -t "=${session_id}:^" Enter || return 1
                break
            fi
            last=$cur
        else
            last=""
            key=Down
            ((cur > want)) && key=Up
            session_tmux send-keys -t "=${session_id}:^" "$key" || return 1
            # Not another key before this one shows: on a slow screen the
            # queued ones would wrap the cursor round to "Exit" before Enter.
            _account_wait_cursor_move "$session_id" "$which" "$cur" || return 1
        fi
        sleep 0.3
        text=$(_trust_capture "$session_id") || return 1
        account_dialog_set "$text" || return 0
        [[ "$ACCOUNT_DIALOG" == "$which" ]] || return 0
    done
    for ((i = 0; i < 25; i++)); do
        text=$(_trust_capture "$session_id") || return 1
        account_dialog_set "$text" || return 0
        [[ "$ACCOUNT_DIALOG" == "$which" ]] || return 0
        sleep 0.2
    done
    return 1
}

# Can profile $2 (loaded) resume the conversation in transcript $1? Claude
# Code resumes one started in its Code Mode only where Code Mode runs: not
# through another endpoint, and not with it turned off. Without this check
# the switch would stop a running claude that then cannot come back.
profile_can_resume() {
    local mode off=""
    _profile_has_var ANTHROPIC_BASE_URL && off=1
    [[ "$(profile_field CLAUDE_CODE_EXPERIMENTAL_CODE_MODE)" == 0 ]] && off=1
    [[ -n "$off" && -f "$1" ]] || return 0
    mode=$(grep -aE '^\{"type":"repl-mode"' "$1" | tail -n 1) || true
    [[ "$mode" != *'"replMode":true'* ]]
}
