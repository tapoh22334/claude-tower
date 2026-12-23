#!/usr/bin/env bash
# shellcheck shell=bash
# session-events.sh - Tower's side of the session record (#242): the hooks
# it passes to Claude, who a prompt comes from, and the lines Tower itself
# writes. Sourced by common.sh. lib/events.sh has the files and their form.

# ----------------------------------------------------------------------------
# Hooks
# ----------------------------------------------------------------------------
# Passed with --settings, which adds to the person's own hooks and applies to
# that one claude only. In ~/.claude/settings.json they would also run for a
# claude outside Tower and for a `claude -p` started inside a session, which
# would then overwrite that session's state.

TOWER_SESSION_HOOK="$(cd "${BASH_SOURCE[0]%/*}/../scripts" && pwd)/session-hook.sh"

# ' --settings <file>' into HOOKS_FLAG, or nothing: for a program that is not
# claude (CLAUDE_TOWER_HOOKS=1 says a wrapper takes the flag too), one whose
# own --settings a second one might replace, CLAUDE_TOWER_HOOKS=0, or a file
# that cannot be written. Such a session is read from its screen alone.
HOOKS_FLAG=""
session_hooks_flag_set() {
    local prog rest file="${TOWER_METADATA_DIR}/session-hooks.json" want have="" tmp q
    HOOKS_FLAG=""
    read -r prog rest <<<"$TOWER_PROGRAM"
    [[ "${CLAUDE_TOWER_HOOKS:-}" != 0 && " $rest" != *" --settings"* ]] || return 0
    [[ "${prog##*/}" == claude || "${CLAUDE_TOWER_HOOKS:-}" == 1 ]] || return 0
    # These paths go inside single quotes inside a JSON string.
    [[ "$TOWER_METADATA_DIR$TOWER_SESSION_HOOK" != *[\'\"\\[:cntrl:]]* ]] || return 0
    _session_hooks_json_set
    want="$HOOKS_JSON"
    [[ -r "$file" ]] && have=$(<"$file")
    if [[ "$have" != "$want" ]]; then
        ensure_metadata_dir
        tmp="${file}.$$"
        if ! { printf '%s\n' "$want" >"$tmp"; } 2>/dev/null || ! mv -f "$tmp" "$file" 2>/dev/null; then
            rm -f "$tmp" 2>/dev/null
            return 0
        fi
    fi
    printf -v q '%q' "$file"
    HOOKS_FLAG=" --settings $q"
}

# Claude Code's names for its hooks appear here and nowhere else; the
# receiver and the record have Tower's own words. No hook runs per tool call.
# The registry is named in each command, so a Tower under test never writes
# into the real one.
HOOKS_JSON=""
_session_hooks_json_set() {
    local pair out=""
    for pair in SessionStart:started UserPromptSubmit:prompt Stop:turn-end \
        StopFailure:turn-end Interrupt:interrupted PermissionRequest:asks SessionEnd:ended; do
        out+="${out:+,}\"${pair%%:*}\":[{\"hooks\":[{\"type\":\"command\",\"timeout\":5,\"command\":"
        out+="\"CLAUDE_TOWER_METADATA_DIR='$TOWER_METADATA_DIR' '$TOWER_SESSION_HOOK' ${pair#*:}\"}]}]"
    done
    HOOKS_JSON="{\"hooks\":{$out}}"
}

# ----------------------------------------------------------------------------
# Who sends a prompt
# ----------------------------------------------------------------------------
# Claude cannot tell text Tower types from text the person types, so the
# sender leaves a mark just before the prompt is submitted and the receiver
# uses it up.
#   $1 session   $2 seconds the mark is good for
session_sender_mark() {
    local id="$1" ttl="$2" from="${CLAUDE_TOWER_SENDER:-}" peer="${CLAUDE_TOWER_SESSION_ID:-}"
    local dir="${TOWER_METADATA_DIR}/senders" tmp
    case "$from" in
        owner | session | auto) ;;
        *) if [[ -n "${CLAUDECODE:-}$peer" ]]; then from=session; else from=owner; fi ;;
    esac
    [[ "$from" == session ]] || peer=""
    [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") 2>/dev/null || return 0
    _events_now_set
    tmp="$dir/.$id.$$"
    { printf '%s %s%s\n' "$((${EVENTS_NOW%.*} + ttl))" "$from" "${peer:+ $peer}" >"$tmp" &&
        mv -f "$tmp" "$dir/$id"; } 2>/dev/null || true
}

session_sender_clear() {
    rm -f "${TOWER_METADATA_DIR}/senders/$1" 2>/dev/null || true
}

# What the hooks said about a run that is over says nothing about the next.
hook_state_clear() {
    rm -f "${TOWER_METADATA_DIR}/state/$1" 2>/dev/null || true
}

# ----------------------------------------------------------------------------
# Tower's own lines
# ----------------------------------------------------------------------------

# Record EVENT of session $2 with its project and, for done and removed, the
# time it was registered. Reads the registry, so call it (or take
# session_event_facts first) before the entry goes.
#   $1 event   $2 session   $3 (optional) more keys, ready JSON
session_event() {
    session_event_facts "$2"
    session_event_write "$@"
}

EVENT_PROJECT="" EVENT_CREATED=""
session_event_facts() {
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    load_metadata "$1" 2>/dev/null || true
    EVENT_CREATED="$META_CREATED_AT"
    EVENT_PROJECT=$(session_project_dir "$1" 2>/dev/null) || EVENT_PROJECT=""
}

session_event_write() {
    local keys="${3:-}"
    if [[ "$1" == "done" || "$1" == removed ]]; then
        _json_str_set "$EVENT_CREATED"
        keys=",\"created\":$JSON_STR$keys"
    fi
    event_log "$2" "$1" tower "$keys" "$EVENT_PROJECT"
}
