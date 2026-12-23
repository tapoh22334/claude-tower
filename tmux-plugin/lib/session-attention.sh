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
#
# A session Tower started with its hooks says when its state changes (#242),
# and that answer is used while nothing contradicts it (_hook_attention). The
# screen and the transcript decide for every other session, and whenever a
# hook did not arrive. A prompt that waits for approval is always read from
# the screen: no hook says it was answered.

ATTENTION=""
# Whether this run of Claude has called a hook at least once.
ATTENTION_HOOKED=false
ATTENTION_SHELLS=0
ATTENTION_AGENTS=0

# What the hooks last said, into HOOK_ATTENTION, while it can be believed.
# act is when the transcript last grew: Claude did something then.
#   working      600 s without a sign of life, the longest a tool may run
#   needs_reply  until the transcript grows; the 10 s are for what Claude
#                itself writes when a turn ends
#   background   the same, and 600 s: a task can end without a word
#   $1 transcript ("" when unknown)
HOOK_ATTENTION=""
_hook_attention() {
    local now act=0
    HOOK_ATTENTION=""
    [[ -n "$HOOK_STATE" ]] || return 0
    if [[ -n "$1" ]]; then
        # In a list build only what is already known: no program per row.
        [[ -z "$TOWER_SNAP_READY" || -n "${TOWER_MEMO["a:$1"]+set}" ]] || return 0
        _memo_activity "$1" || true
        act="$MEMO_ACTIVITY"
        [[ "$act" =~ ^[0-9]+$ ]] || return 0
    fi
    printf -v now '%(%s)T' -1 2>/dev/null || now=$(date +%s)
    case "$HOOK_STATE" in
        working) ((now - (act > HOOK_TS_S ? act : HOOK_TS_S) <= 600)) || return 0 ;;
        needs_reply) ((act <= HOOK_TS_S + 10)) || return 0 ;;
        background) ((act <= HOOK_TS_S + 10 && now - HOOK_TS_S <= 600)) || return 0 ;;
        *) return 0 ;;
    esac
    HOOK_ATTENTION="$HOOK_STATE"
}

# Sets ATTENTION, ATTENTION_SHELLS, ATTENTION_AGENTS and ATTENTION_HOOKED.
# Call it bare, not under $(...): the globals are the result.
#   $1 session id (tower_<id>)   $2 its state from list_all_sessions
#   $3 (optional) the pane text, for tests; captured when omitted
session_attention() {
    local session_id="$1" state="$2" text jsonl
    ATTENTION="" ATTENTION_SHELLS=0 ATTENTION_AGENTS=0 ATTENTION_HOOKED=false
    HOOK_STATE=""
    case "$state" in
        dormant | dead | lost) ;;
        *) if hook_state_read "$session_id"; then ATTENTION_HOOKED=true; fi ;;
    esac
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
            elif tower_snapshot_pane "$session_id"; then
                text="$TOWER_PANE_TEXT"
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

    _memo_cid "$session_id"
    _memo_jsonl "$MEMO_CID" || true
    jsonl="$MEMO_JSONL"
    if [[ -n "${3+set}" ]]; then
        text="$3"
    elif [[ "$state" != external ]] && tower_snapshot_pane "$session_id"; then
        text="$TOWER_PANE_TEXT"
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
    _hook_attention "$jsonl"
    if ((PANE_WORKING)); then
        # Whatever the hooks said last: /compact, or a Stop hook that sends
        # Claude back to work, runs on after the end of a turn.
        ATTENTION=working
        return 0
    fi
    # The whole screen, not its tail: a prompt's choices can wrap above the
    # last 8 lines (#195). Blank lines dropped without a grep.
    tower_nonblank_lines "$text"
    _classify_pane_wait_set "$TOWER_NONBLANK"
    case "$PANE_WAIT_KIND" in
        permission | question)
            ATTENTION=needs_approval
            return 0
            ;;
    esac
    if [[ -n "$HOOK_ATTENTION" ]]; then
        ATTENTION="$HOOK_ATTENTION"
    elif ((ATTENTION_SHELLS > 0 || ATTENTION_AGENTS > 0)); then
        ATTENTION=background
    else
        ATTENTION=needs_reply
    fi
    return 0
}
