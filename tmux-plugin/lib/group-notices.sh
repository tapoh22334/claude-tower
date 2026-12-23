#!/usr/bin/env bash
# group-notices.sh - Tell a group's conductor that one of its sessions is done
# (#239). Sourced by common.sh.
#
# tower done writes a line to <gid>.notices and starts one deliverer
# (scripts/group-deliver.sh) detached, so marking a session done never waits
# for the conductor. The deliverer types the line into the conductor's
# session as tower send does, and holds it back while that would do harm:
#   - the conductor is not running (restoring it starts a deliverer again)
#   - a permission prompt or a question is on its screen: the text would
#     answer it
#   - its input box holds text the person has not sent: the notice would be
#     joined to it and submitted
#   - its pane is scrolled back (copy mode): Enter would go to tmux
#   - a shell is in front, the program having ended: the text would run as a
#     command. So a program started through a shell script that stays in
#     front gets no notices.
#   - it is marked done: a message takes the mark off, and with it the
#     summary the person has not read yet
#
# <gid>.notices, one session per line, oldest first: <id>\t<name>\t<url or empty>

GROUP_NOTICES_FILE=""
_group_notices_file() { GROUP_NOTICES_FILE="${TOWER_METADATA_DIR}/${1}.notices"; }

# How many notices wait for the conductor of group $1, into GROUP_UNSENT. No
# fork: the Navigator asks for every heading. Call it bare.
GROUP_UNSENT=0
group_unsent_set() {
    local line
    GROUP_UNSENT=0
    _group_notices_file "$1"
    [[ -s "$GROUP_NOTICES_FILE" ]] || return 0
    while IFS= read -r line; do
        GROUP_UNSENT=$((GROUP_UNSENT + 1))
    done <"$GROUP_NOTICES_FILE"
    return 0
}

# Start the deliverer of group $1 when it has something to deliver. A second
# one for the same group exits at once.
group_notices_start() {
    _group_notices_file "$1"
    [[ -s "$GROUP_NOTICES_FILE" ]] || return 0
    # Its own session, and no inherited descriptor: tower done runs inside
    # $(...), which would otherwise wait for it (a test harness waits on 3).
    setsid "$TOWER_GROUP_DELIVER" "$1" </dev/null >/dev/null 2>&1 3>&- 4>&- 9>&- &
    disown $! 2>/dev/null || true
    return 0
}

# A session runs again: if it conducts a group, hand it what has waited.
group_conductor_back() {
    [[ -s "$TOWER_GROUPS_FILE" ]] || return 0
    groups_load
    if group_led_set "$1"; then group_notices_start "$GROUP_LED"; fi
    return 0
}

# The last web address in $1, into LAST_URL ("" when none).
LAST_URL=""
_last_url_set() {
    local LC_ALL=C rest="$1" url="" re='https?://[!#-;=?-~]+'
    LAST_URL=""
    while [[ "$rest" =~ $re ]]; do
        url="${BASH_REMATCH[0]}"
        rest="${rest#*"$url"}"
        # Closing punctuation belongs to the sentence around it.
        while [[ "$url" == *[\)\].,\;:\'] ]]; do url="${url%?}"; done
        LAST_URL="$url"
    done
}

# Append, or replace the line of the same session. Under the groups' lock.
_group_notice_add() {
    local gid="$1" id="$2" row="$3" tmp
    _group_notices_file "$gid"
    tmp="${GROUP_NOTICES_FILE}.${BASHPID}"
    if {
        if [[ -f "$GROUP_NOTICES_FILE" ]]; then grep -v "^$id"$'\t' "$GROUP_NOTICES_FILE" || true; fi
        printf '%s\n' "$row"
    } >"$tmp" 2>/dev/null && mv -f "$tmp" "$GROUP_NOTICES_FILE"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

# Take the lines in $2 off the file; what was added meanwhile stays.
_group_notices_drop() {
    local tmp
    _group_notices_file "$1"
    [[ -f "$GROUP_NOTICES_FILE" ]] || return 0
    tmp="${GROUP_NOTICES_FILE}.${BASHPID}"
    grep -vxF -e "$2" "$GROUP_NOTICES_FILE" >"$tmp" 2>/dev/null || true
    if [[ -s "$tmp" ]]; then
        mv -f "$tmp" "$GROUP_NOTICES_FILE"
    else
        rm -f "$tmp" "$GROUP_NOTICES_FILE"
    fi
}

# Session $1 has just become done with summary $2: queue the notice for its
# conductor. Nothing to do when it is in no group, its group has no
# conductor, it is the conductor, or the conductor marked it itself.
group_notice_done() {
    local id="$1" summary="$2" gid lead name title
    [[ -s "$TOWER_GROUPS_FILE" ]] || return 0
    groups_load
    group_of_set "$id" || return 0
    gid="$GROUP_OF"
    lead="${TOWER_GROUP_CONDUCTOR[$gid]}"
    [[ -n "$lead" && "$lead" != "$id" && "$(current_tower_session)" != "$lead" ]] || return 0
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    load_metadata "$id" 2>/dev/null || true
    name="$META_SESSION_NAME"
    if [[ -z "$name" ]]; then
        title=$(get_session_title "$(live_claude_id "$id")" 2>/dev/null) || title=""
        _truncate_display_set "$title" 60
        name="${TRUNCATED:-${id#tower_}}"
    fi
    name="${name//[$'\x01'-$'\x1f'$'\x7f']/ }"
    _last_url_set "$summary"
    _with_groups_lock _group_notice_add "$gid" "$id" "$id"$'\t'"$name"$'\t'"$LAST_URL" || return 1
    group_notices_start "$gid"
}

# --- delivering ------------------------------------------------------------------

# Line $1 of capture-pane -e without its escape sequences and without what is
# drawn dim, into UNDIMMED.
UNDIMMED=""
_undimmed_set() {
    local rest="$1" csi=$'\033[' dim=0 rev=0 cell="" params final text i
    local -a p
    UNDIMMED=""
    while [[ "$rest" == *"$csi"* ]]; do
        text="${rest%%"$csi"*}"
        if ((!dim)) && [[ -n "$text" ]]; then
            UNDIMMED+="$cell"
            cell=""
            # The cursor on the first letter of a suggestion: the one cell
            # is drawn reversed, not dim. What follows tells.
            if ((rev && ${#text} == 1)); then cell="$text"; else UNDIMMED+="$text"; fi
        fi
        rest="${rest#*"$csi"}"
        params="${rest%%[A-Za-z]*}"
        final="${rest:${#params}:1}"
        rest="${rest:${#params}+1}"
        [[ "$final" == m ]] || continue
        IFS=';' read -ra p <<<"${params:-0}"
        for ((i = 0; i < ${#p[@]}; i++)); do
            case "${p[$i]}" in
                38 | 48) if [[ "${p[i + 1]:-}" == 5 ]]; then i=$((i + 2)); else i=$((i + 4)); fi ;;
                2)
                    dim=1
                    cell=""
                    ;;
                7) rev=1 ;;
                27) rev=0 ;;
                "" | 0 | 00)
                    dim=0
                    rev=0
                    ;;
                22) dim=0 ;;
            esac
        done
    done
    UNDIMMED+="$cell"
    ((dim)) || UNDIMMED+="$rest"
}

# What is typed in the input box on the screen $1 (capture-pane -e), into
# PANE_INPUT; fails when there is no box. The box is the last line that starts with ❯ and a no-break space, which a shell prompt or a
# menu cursor does not have, up to the rule below it. Dim text in it is a
# suggestion, not something typed.
PANE_INPUT=""
pane_input_set() {
    local line box="" seen=0 nbsp=$'\xc2\xa0'
    while IFS= read -r line; do
        [[ "$line" == *❯* ]] || ((seen == 1)) || continue
        _undimmed_set "$line"
        if [[ "$UNDIMMED" == "❯$nbsp"* ]]; then
            box="${UNDIMMED#"❯$nbsp"}"
            seen=1
        elif ((seen == 1)); then
            if [[ "$UNDIMMED" == ─* ]]; then seen=2; else box+="$UNDIMMED"; fi
        fi
    done <<<"$1"
    ((seen)) || return 1
    PANE_INPUT="${box//"$nbsp"/}"
}

# No box on the screen is not empty: the program is starting, or shows
# something else.
pane_input_empty() {
    pane_input_set "$1" || return 1
    [[ -z "${PANE_INPUT//[[:space:]]/}" ]]
}

# Is session $1 in front of its keyboard: running, not scrolled back, with no
# prompt to answer and no summary to read? Leaves its screen in LEAD_SCREEN.
LEAD_SCREEN=""
_conductor_free() {
    local kind pane
    pane=$(session_tmux display-message -p -t "=${1}:^" '#{pane_in_mode} #{pane_current_command}' 2>/dev/null) || return 1
    case "$pane" in
        "0 sh" | "0 bash" | "0 zsh" | "0 dash" | "0 fish" | "0 ksh" | "0 csh" | "0 tcsh") return 1 ;;
        "0 "?*) ;;
        *) return 1 ;;
    esac
    if session_done_current "$1"; then return 1; fi
    kind=$(get_wait_state "$1" 2>/dev/null) || kind=""
    [[ "$kind" != permission && "$kind" != question ]] || return 1
    LEAD_SCREEN=$(session_tmux capture-pane -e -p -t "=${1}:^" 2>/dev/null)
}

# A notice was typed into session $1 but not submitted: a prompt came up in
# between. What to do with it now, once the session is free again:
#   0 submitted now
#   1 something else is in the input: wait until the person has sent it
#   2 the input is empty: send it again. The prompt may have taken the keys, or
#     the program was started anew. The person may also have submitted it, but
#     nothing on the screen tells these apart for certain, and a notice that
#     comes twice does less harm than one that is lost.
_typed_notice_settle() {
    local box typed="${NOTICE_TYPED//[[:space:]]/}"
    pane_input_set "$LEAD_SCREEN" || return 1
    box="${PANE_INPUT//[[:space:]]/}"
    [[ -n "$box" ]] || return 2
    [[ "$box" == "$typed" ]] || return 1
    CLAUDE_TOWER_SENDER=session session_sender_mark "$1" 15
    session_tmux send-keys -t "=${1}:^" Enter 2>/dev/null
}

# One notice as the conductor reads it, into NOTICE_TEXT; fails for a session
# that has gone back to work since. $1 group name, $2 a line of the file.
NOTICE_TEXT=""
_notice_text_set() {
    local id="${2%%$'\t'*}" rest="${2#*$'\t'}" name url
    name="${rest%%$'\t'*}"
    url="${rest#*$'\t'}"
    NOTICE_TEXT="[tower] Session \"$name\" in group \"$1\" is done."
    if [[ -n "$url" ]]; then NOTICE_TEXT+=" Report: $url"; fi
    if is_session_done "$id"; then
        NOTICE_TEXT+=" Summary: tower done --show --session $id"
    elif has_metadata "$id"; then
        return 1
    else
        NOTICE_TEXT+=" It has since been removed from Tower ($id)."
    fi
}

# The notice left in the input of session NOTICE_TYPED_TO, and its lines.
NOTICE_TYPED="" NOTICE_TYPED_TO="" NOTICE_TYPED_LINES=""

# Try once to hand over everything that waits for group $1's conductor.
#   0 nothing is left    1 try again later    2 no one to tell
group_notices_deliver() {
    local gid="$1" lead line all text="" rc=0 settled=0
    groups_load
    _group_notices_file "$gid"
    [[ -s "$GROUP_NOTICES_FILE" ]] || return 0
    lead="${TOWER_GROUP_CONDUCTOR[$gid]:-}"
    [[ -n "$lead" ]] || return 2
    _conductor_free "$lead" || return 1
    if [[ -n "$NOTICE_TYPED" && "$NOTICE_TYPED_TO" == "$lead" ]]; then
        _typed_notice_settle "$lead" || settled=$?
        ((settled != 1)) || return 1
        NOTICE_TYPED=""
        if ((settled == 0)); then
            _with_groups_lock _group_notices_drop "$gid" "$NOTICE_TYPED_LINES"
            [[ ! -s "$GROUP_NOTICES_FILE" ]] || return 1
            return 0
        fi
    fi
    pane_input_empty "$LEAD_SCREEN" || return 1
    all=$(<"$GROUP_NOTICES_FILE")
    while IFS= read -r line; do
        if _notice_text_set "${TOWER_GROUP_NAME[$gid]}" "$line"; then
            text+="${text:+$'\n'}$NOTICE_TEXT"
        fi
    done <<<"$all"
    if [[ -n "$text" ]]; then
        # Said outright: the Navigator starts this too, and nobody typed it.
        printf '%s' "$text" | CLAUDE_TOWER_SENDER=session "${TOWER_GROUP_DELIVER%/*}/session-send.sh" "$lead" --text-file - >/dev/null 2>&1 || rc=$?
        if ((rc == 3)); then
            NOTICE_TYPED="$text"
            NOTICE_TYPED_TO="$lead"
            NOTICE_TYPED_LINES="$all"
        fi
        ((rc == 0)) || return 1
    fi
    _with_groups_lock _group_notices_drop "$gid" "$all"
    [[ ! -s "$GROUP_NOTICES_FILE" ]] || return 1
}

TOWER_GROUP_DELIVER="$(cd "${BASH_SOURCE[0]%/*}/../scripts" && pwd)/group-deliver.sh"
