#!/usr/bin/env bash
# session-hook.sh - What Claude Code runs when a session's state changes
# (#242). Usage: session-hook.sh started|prompt|turn-end|interrupted|asks|ended
#
# Tower passes the hooks that call this to every claude it starts
# (lib/session-events.sh); the hook's JSON comes on stdin and the Tower
# session's id in CLAUDE_TOWER_SESSION_ID. It writes state/<id>, one line of
# the record (lib/events.sh) and, at the end of a turn, pending/<id>: what of
# this session would be lost if it ended now (lib/stop-done.sh).
#
# It says nothing and always exits 0. What a UserPromptSubmit or SessionStart
# hook prints goes into Claude's context, and a failing one is shown to the
# person or holds the prompt back. It does not load common.sh, and on its
# usual path cat is the one program it starts: it runs on every prompt.
#
# A running session keeps the settings it was started with, so the words
# above only ever grow. An unknown one does nothing.

exec >/dev/null 2>&1

TOWER_METADATA_DIR="${CLAUDE_TOWER_METADATA_DIR:-$HOME/.claude-tower/metadata}"
id="${CLAUDE_TOWER_SESSION_ID:-}"
source "${BASH_SOURCE[0]%/*}/../lib/events.sh" || exit 0

# Taken before stdin is read: this is when it happened.
_events_now_set
ts="$EVENTS_NOW"

# The keys are matched as text. In a JSON string a quote is written \", so a
# key with its own quotes ("source":) cannot come from what somebody typed.
# cat, not $(</dev/stdin): stdin is a socket, which cannot be opened again.
payload=$(cat)

[[ "$id" =~ ^tower_[A-Za-z0-9_-]+$ ]] || exit 0
# Removed from Tower: a hook still under way must not bring its files back.
# Only here, after all of stdin is read: Claude is still writing it.
[[ -e "$TOWER_METADATA_DIR/$id.meta" ]] || exit 0

# enter STATE: record it; ENTERED holds the key for the line when it is news.
ENTERED=""
enter() {
    hook_state_read "$id"
    ENTERED=""
    [[ "$HOOK_STATE" == "$1" ]] || ENTERED=",\"state\":\"$1\""
    hook_state_write "$id" "$1" "$ts"
}

# A change of state that is not a prompt: a line only when it is news.
turn() {
    enter "$1"
    [[ -z "$ENTERED" ]] || event_log "$id" state hook "$ENTERED" "" "$ts"
}

# 1 when list $1 of the payload has something in it, 0 when it is empty, and
# "-" when an older Claude Code does not send it: not told is not empty.
LISTED=""
listed() {
    LISTED=-
    if [[ "$payload" == *"\"$1\":[]"* ]]; then
        LISTED=0
    elif [[ "$payload" == *"\"$1\":["* ]]; then
        LISTED=1
    fi
}

# Written over in place, always the same length, as hook_state_write.
pending() {
    local dir="$TOWER_METADATA_DIR/pending" tasks
    listed background_tasks
    tasks="$LISTED"
    listed session_crons
    [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") || return 0
    printf '%s %s %s\n' "$ts" "$tasks" "$LISTED" 1<>"$dir/$id"
}

case "${1:-}" in
    started)
        # Compaction restarts nothing: Claude goes on with its turn.
        [[ "$payload" == *'"source":"compact"'* ]] && exit 0
        why=start
        [[ "$payload" == *'"source":"resume"'* ]] && why=resume
        [[ "$payload" == *'"source":"clear"'* ]] && why=clear
        keys=",\"why\":\"$why\""
        [[ "$payload" =~ \"session_id\":\"([0-9a-fA-F-]{36})\" ]] && keys+=",\"cid\":\"${BASH_REMATCH[1]}\""
        enter needs_reply
        event_log "$id" run hook "$keys,\"state\":\"needs_reply\"" "" "$ts"
        ;;
    prompt)
        # A subagent's own prompt is not one this session was given.
        [[ "$payload" == *'"agent_id":'* ]] && exit 0
        case "$payload" in
            # Written by Claude Code itself: a background task ended, a
            # subagent reported. This is the one list of these marks.
            *'"prompt":"<task-notification'* | *'"prompt":"<agent-message'* | *'"prompt":"<system-reminder'*)
                SENDER_FROM=auto SENDER_PEER=""
                ;;
            *) session_sender_take "$id" ;;
        esac
        enter working
        event_log "$id" input hook \
            ",\"from\":\"$SENDER_FROM\"${SENDER_PEER:+,\"peer\":\"$SENDER_PEER\"}$ENTERED" "" "$ts"
        ;;
    turn-end)
        # A Claude Code too old to list the background tasks: the reply is due.
        if [[ "$payload" == *'"background_tasks":['* && "$payload" != *'"background_tasks":[]'* ]]; then
            turn background
        else
            turn needs_reply
        fi
        pending
        ;;
    interrupted) turn needs_reply ;;
    asks) turn needs_approval ;;
    ended)
        [[ "$payload" == *'"reason":"clear"'* ]] && exit 0
        [[ -e "$TOWER_METADATA_DIR/state/$id" ]] && : >"$TOWER_METADATA_DIR/state/$id"
        event_log "$id" end hook "" "" "$ts"
        ;;
esac
exit 0
