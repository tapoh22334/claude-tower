#!/usr/bin/env bash
# shellcheck shell=bash
# events.sh - What happened to each session, one JSON line per event (#242).
#
# Two readers: scripts/session-hook.sh, which Claude Code runs on every
# prompt and at the end of every turn, and common.sh. So this file depends on
# nothing but TOWER_METADATA_DIR, and its usual path starts no program.
#
#   events/events-YYYY-MM.jsonl   the record; programs outside Tower read it
#   state/<id>                    "<state> <time>", what the hooks last said
#   senders/<id>                  "<expires> <who> [<peer>]", who sends the
#                                 next prompt
#
# In directories of their own: the cache of tower list --json is dropped when
# the metadata directory itself changes, and a prompt must not do that.
#
# The record is a contract (README, "The session record"): add keys freely,
# raise "v" only when one changes its meaning or goes away. It never holds a
# prompt, a reply, a summary or a session's name.

[[ -n "${_TOWER_EVENTS_LOADED:-}" ]] && return 0
_TOWER_EVENTS_LOADED=1

# Now, as "<seconds>.<ms>", into EVENTS_NOW. The separator of EPOCHREALTIME
# follows the locale; the record's does not.
EVENTS_NOW=""
_events_now_set() {
    local t="${EPOCHREALTIME_TEST:-${EPOCHREALTIME:-}}"
    if [[ "$t" =~ ^([0-9]+)[^0-9]([0-9]{3}) ]]; then
        EVENTS_NOW="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
        return 0
    fi
    printf -v t '%(%s)T' -1 2>/dev/null || t=$(date +%s)
    EVENTS_NOW="$t.000"
}

# A JSON string literal into JSON_STR, without a subshell. Backslash and
# quote escaped, tab/newline/CR spelled out, any other control character
# dropped: one stray byte must not make a line unparseable. Call it bare.
JSON_STR=""
_json_str_set() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//[$'\x01'-$'\x1f']/}"
    JSON_STR="\"${s}\""
}

# event_log ID EVENT SOURCE [KEYS] [PROJECT] [TIME]
# Append one line. KEYS is ready JSON (',"state":"working"'). A line is one
# printf of at most 512 bytes to a file opened for append, so lines written
# at the same moment by several sessions do not mix; PROJECT is left out when
# it alone would make the line longer. Never fails its caller.
event_log() {
    local LC_ALL=C
    local id="$1" ev="$2" src="$3" keys="${4:-}" project="${5:-}" ts="${6:-}"
    local dir="${TOWER_METADATA_DIR}/events" month line with file
    if [[ -z "$ts" ]]; then
        _events_now_set
        ts="$EVENTS_NOW"
    fi
    line="{\"v\":1,\"ts\":${ts},\"id\":\"${id}\",\"ev\":\"${ev}\",\"src\":\"${src}\"${keys}"
    if [[ -n "$project" ]]; then
        _json_str_set "$project"
        with="${line},\"project\":${JSON_STR}"
        ((${#with} > 510)) || line="$with"
    fi
    ((${#line} <= 510)) || return 0
    printf -v month '%(%Y-%m)T' -1 2>/dev/null || month=$(date +%Y-%m)
    file="$dir/events-$month.jsonl"
    if [[ ! -e "$file" ]]; then
        [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") 2>/dev/null || return 0
        _events_prune "$dir" "$month"
    fi
    { printf '%s}\n' "$line" >>"$file"; } 2>/dev/null || true
    return 0
}

# Remove the files more than CLAUDE_TOWER_EVENTS_KEEP_MONTHS (24) months
# older than month $2.
_events_prune() {
    local dir="$1" now="$2" keep="${CLAUDE_TOWER_EVENTS_KEEP_MONTHS:-24}" f m
    [[ "$keep" =~ ^[0-9]{1,4}$ ]] || keep=24
    keep=$((10#$keep))
    now=$((10#${now%-*} * 12 + 10#${now#*-}))
    for f in "$dir"/events-[0-9][0-9][0-9][0-9]-[0-9][0-9].jsonl; do
        [[ -e "$f" ]] || continue
        m="${f##*/events-}"
        m="${m%.jsonl}"
        if ((now - (10#${m%-*} * 12 + 10#${m#*-}) > keep)); then rm -f "$f" 2>/dev/null; fi
    done
    return 0
}

# What the hooks last said about session $1, into HOOK_STATE and HOOK_TS
# (whole seconds in HOOK_TS_S); empty and 0 when there is nothing readable.
# No program is started: the list asks this of every row.
HOOK_STATE="" HOOK_TS=0 HOOK_TS_S=0
hook_state_read() {
    local s="" t="" f="${TOWER_METADATA_DIR}/state/$1"
    HOOK_STATE="" HOOK_TS=0 HOOK_TS_S=0
    [[ -s "$f" ]] || return 1
    read -r s t <"$f" 2>/dev/null
    [[ "$t" =~ ^[0-9]+\.[0-9]{3}$ ]] || return 1
    case "$s" in
        working | background | needs_reply | needs_approval) ;;
        *) return 1 ;;
    esac
    HOOK_STATE="$s" HOOK_TS="$t" HOOK_TS_S="${t%.*}"
}

# hook_state_write ID STATE TIME. Hooks of one session can overlap, and
# nothing orders them: an older one leaves a newer answer alone. Written over
# the old line in place, always the same 30 bytes: emptied first, as > does,
# the file would now and then read as no answer at all.
hook_state_write() {
    local dir="${TOWER_METADATA_DIR}/state"
    if hook_state_read "$1" && ((10#${HOOK_TS/./} > 10#${3/./})); then return 0; fi
    [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") 2>/dev/null || return 0
    { printf '%-14s %s\n' "$2" "$3" 1<>"$dir/$1"; } 2>/dev/null || true
}

# Who sent the prompt that session $1 is taking now, into SENDER_FROM and
# SENDER_PEER, and the mark is used up. No mark, or one past its time: the
# person typed it.
SENDER_FROM="" SENDER_PEER=""
session_sender_take() {
    local expires="" from="" peer="" f="${TOWER_METADATA_DIR}/senders/$1"
    SENDER_FROM=owner SENDER_PEER=""
    [[ -s "$f" ]] || return 0
    read -r expires from peer <"$f" 2>/dev/null
    { : >"$f"; } 2>/dev/null || true
    [[ "$expires" =~ ^[0-9]+$ ]] || return 0
    _events_now_set
    ((${EVENTS_NOW%.*} <= expires)) || return 0
    case "$from" in
        owner | session | auto) SENDER_FROM="$from" ;;
        *) return 0 ;;
    esac
    [[ "$peer" =~ ^tower_[A-Za-z0-9_-]+$ ]] && SENDER_PEER="$peer"
    return 0
}
