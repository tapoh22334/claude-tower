#!/usr/bin/env bash
# shellcheck shell=bash
# session-attention.sh - Does a session need a person? (#174)
#
# One answer per session, for programs that cannot read the screen: the MCP
# server reading the list aloud, and anything else that asks "which sessions
# are waiting on me". state and wait alone misled a reader: a session busy
# only with a background shell reported wait=input, read as "stopped" while
# its row was spinning, and the reader had to know #133 to tell.
#
#   working         Claude is in a turn (its token counter is on screen)
#   background      the turn ended, but a background shell or agent runs;
#                   Claude usually resumes on its own when it ends
#   needs_reply     the turn ended and nothing runs: waiting for the next
#                   instruction
#   needs_approval  a permission prompt or a numbered question is on screen
#   dormant         not running (tower restore brings it back)
#   broken          its directory or transcript is gone
#
# Only needs_reply and needs_approval need a person.

ATTENTION=""
ATTENTION_SHELLS=0
ATTENTION_AGENTS=0

# Sets ATTENTION, ATTENTION_SHELLS and ATTENTION_AGENTS. Call it bare, not
# under $(...): the globals are the result.
#   $1 session id (tower_<id>)   $2 its state from list_all_sessions
#   $3 (optional) the pane text, for tests; captured when omitted
session_attention() {
    local session_id="$1" state="$2" text jsonl
    ATTENTION="" ATTENTION_SHELLS=0 ATTENTION_AGENTS=0
    case "$state" in
        dormant)
            ATTENTION=dormant
            return 0
            ;;
        dead | lost)
            ATTENTION=broken
            return 0
            ;;
        starting)
            # Before its transcript exists Claude can be held at the
            # folder-trust dialog (#194), which is waiting on a person.
            if [[ -n "${3+set}" ]]; then
                text="$3"
            else
                text=$(session_tmux capture-pane -t "=${session_id}:^" -p 2>/dev/null) || text=""
            fi
            if pane_shows_trust_dialog "$text"; then
                ATTENTION=needs_approval
            else
                ATTENTION=working
            fi
            return 0
            ;;
    esac

    jsonl=$(find_session_jsonl "$(live_claude_id "$session_id")" 2>/dev/null) || jsonl=""
    if [[ -n "${3+set}" ]]; then
        text="$3"
    elif [[ "$state" == external ]] ||
        ! text=$(session_tmux capture-pane -t "=${session_id}:^" -p 2>/dev/null); then
        # No pane to read (an external process): the transcript's age is all
        # there is.
        if [[ -n "$jsonl" ]] && is_session_busy "$jsonl"; then
            ATTENTION=working
        else
            ATTENTION=needs_reply
        fi
        return 0
    fi

    _pane_scan "$text"
    ATTENTION_SHELLS=$PANE_SHELLS
    # Claude keeps a finished agent's row on screen; the transcript says
    # which are still in flight (as is_session_busy does).
    if ((PANE_AGENTS > 0)) && [[ -n "$jsonl" ]]; then
        ATTENTION_AGENTS=$(transcript_running_agents "$jsonl")
    fi
    if ((PANE_WORKING)); then
        ATTENTION=working
        return 0
    fi
    local screen
    # The whole screen, not its tail: a prompt's choices can wrap above the
    # last 8 lines (#195). || true: an empty screen has no line for grep to
    # keep, and callers run under set -e with pipefail.
    screen=$(grep -v '^$' <<<"$text") || true
    case "$(classify_pane_wait "$screen")" in
        permission | question)
            ATTENTION=needs_approval
            return 0
            ;;
    esac
    if ((ATTENTION_SHELLS > 0 || ATTENTION_AGENTS > 0)); then
        ATTENTION=background
    else
        ATTENTION=needs_reply
    fi
    return 0
}
