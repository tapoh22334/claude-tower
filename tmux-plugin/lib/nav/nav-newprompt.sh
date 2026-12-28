#!/usr/bin/env bash
# shellcheck shell=bash
# nav-newprompt.sh - The first-instruction prompt of a new session
# (value/007-nav-new-session-prompt).
#
# Enter (or i) on a project row opens a one-line prompt in place of the
# footer, as `:` does. What is typed becomes the new session's first prompt:
# the session starts in the background and runs it, and the list takes keys
# again at once — Claude's start-up is no longer something to wait for. An
# empty Enter starts a session with no prompt, as Enter did before; Esc, or
# Backspace on an empty line, starts nothing.

NAV_NEWP_PROMPT=0  # 1 while the prompt is open
NAV_NEWP_INPUT=""  # text typed so far
NAV_NEWP_NAME=""   # project name shown ahead of the input
NAV_NEWP_FOOTER="" # prompt line, filled by _newp_footer
NAV_NEWP_FILE=""   # after Enter: the file holding the prompt, "" for none
NAV_NEWP_PROFILE="" # the profile the session will start with (nav-profile.sh)

# The prompt line, into NAV_NEWP_FOOTER. Returns 1 when the prompt is
# closed. The input is cut from the left so the end being typed stays seen.
# The chosen profile's name shows ahead of the ❯ when it is not claude, and
# Ctrl-P cycles it (REQ-012-023).
_newp_footer() {
    NAV_NEWP_FOOTER=""
    [[ $NAV_NEWP_PROMPT -eq 1 ]] || return 1
    local room=36 tag="" keys="↵:start esc:cancel"
    if [[ "$NAV_NEWP_NAME" == *" → "* ]]; then room=20; fi
    if [[ -n "$NAV_NEWP_PROFILE" && "$NAV_NEWP_PROFILE" != "$PROFILE_CLAUDE" ]]; then
        tag=" [${NAV_NEWP_PROFILE}]"
    fi
    ((${#PROFILE_NAMES[@]} > 1)) && keys="↵:start ^P:profile esc:cancel"
    _quick_cmd_tail "$NAV_NEWP_INPUT" "$room"
    NAV_NEWP_FOOTER="${NAV_NEWP_NAME}${tag}❯ ${QUICK_CMD_TAIL}▏  ${keys}"
    return 0
}

# Write prompt text $1 to a new file and print its path. It sits in the
# metadata dir, where session-add.sh moves it to <id>.prompt.
_newp_write() {
    local tmp
    ensure_metadata_dir || return 1
    tmp=$(mktemp "${TOWER_METADATA_DIR}/.prompt.XXXXXX") || return 1
    printf '%s\n' "$1" >"$tmp" || { rm -f "$tmp"; return 1; }
    echo "$tmp"
}

# The prompt sub-loop. $1 = selected index, $2 = project dir, $3 = the group
# the session will join, by name ("" for none). Returns 0
# when a session is to be started, with NAV_NEWP_FILE set to the prompt's
# file ("" for none); 1 when cancelled. The cursor does not move here.
new_session_prompt() {
    local sel="$1" dir="$2" key="" rc=0 text next="" held="" has_held=0
    NAV_NEWP_FILE=""
    NAV_NEWP_INPUT=""
    NAV_NEWP_NAME="${dir%/}"
    NAV_NEWP_NAME="${NAV_NEWP_NAME##*/}"
    _quick_cmd_tail "$NAV_NEWP_NAME" 16
    NAV_NEWP_NAME="$QUICK_CMD_TAIL"
    if [[ -n "${3:-}" ]]; then
        _truncate_display_set "$3" 14
        NAV_NEWP_NAME+=" → $TRUNCATED"
    fi
    NAV_NEWP_PROMPT=1
    while true; do
        rc=0
        if ((has_held)); then
            key="$held"
            has_held=0
        else
            render_list "$sel"
            nav_read_key key "$TICK_INTERVAL" || rc=$?
        fi
        [[ $rc -eq 2 ]] && exit 0
        if [[ $rc -ne 0 ]]; then
            SPIN_TICK=$(((SPIN_TICK + 1) % 1000000))
            _flush_pending_view_signal
            continue
        fi
        case "$key" in
            '') # Enter
                # A pasted multi-line instruction arrives as lines with
                # nothing between them: a newline followed at once by more
                # input is part of the text, not Enter. Otherwise the rest
                # would reach the list as keys — r, D, or another Enter on
                # the project row, which is still selected.
                next=""
                if IFS= read -rsn1 -t 0.02 next 2>/dev/null; then
                    NAV_NEWP_INPUT+=" "
                    held="$next"
                    has_held=1
                    continue
                fi
                text="${NAV_NEWP_INPUT#"${NAV_NEWP_INPUT%%[![:space:]]*}"}"
                text="${text%"${text##*[![:space:]]}"}"
                NAV_NEWP_PROMPT=0
                NAV_NEWP_INPUT=""
                if [[ -n "$text" ]]; then
                    NAV_NEWP_FILE=$(_newp_write "$text") || {
                        _nav_hint "✗ Could not save the instruction"
                        return 1
                    }
                fi
                return 0
                ;;
            $'\x1b')
                nav_read_escape
                if [[ -z "$NAV_ESC_SEQ" ]]; then
                    break
                fi
                ;;
            $'\x7f' | $'\b')
                [[ -z "$NAV_NEWP_INPUT" ]] && break
                NAV_NEWP_INPUT="${NAV_NEWP_INPUT%?}"
                ;;
            $'\x15') # Ctrl-U
                NAV_NEWP_INPUT=""
                ;;
            $'\x10') # Ctrl-P: the next profile for the session to start with
                _profile_cycle_new
                ;;
            [[:cntrl:]]) continue ;;
            *) NAV_NEWP_INPUT+="$key" ;;
        esac
    done
    NAV_NEWP_PROMPT=0
    NAV_NEWP_INPUT=""
    return 1
}
