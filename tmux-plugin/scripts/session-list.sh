#!/usr/bin/env bash
# session-list.sh - List all claude-tower sessions
# Usage: session-list.sh [FORMAT] | [--long | --json] [--state STATE]
#   FORMAT: raw (default), pretty

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-list.sh"

# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

# Options (the long form for scripts and the non-interactive `:` Claude):
#   --long        one line per session, tab-separated:
#                 id  state  name  title  dir  transcript
#                 (name = the registry name, "" when none; title = the
#                 first prompt; dir and transcript "" when unknown)
#   --json        a JSON array, one object per session (#157), for programs
#                 such as the MCP server: id, state, wait, name, title, dir,
#                 transcript, last_activity, attention, shells, agents,
#                 shares_conversation_with (another running session whose
#                 pane runs the same conversation; "" when none, #176),
#                 done (marked done with `tower done`, #186), done_at (epoch
#                 seconds, 0 when not done) and summary ("" when not done).
#                 group (name), group_id and conductor (true for the one
#                 that conducts it; "" and false when in no group, #239).
#                 held: why a done session is not stopped yet (#271); ""
#                 when it is stopped, about to be, or not to be stopped.
#                 wait is the older, raw signal (input, permission, question;
#                 "" when working or not running). attention is the answer to
#                 "does it need a person" (see lib/session-attention.sh): only
#                 needs_reply and needs_approval do. shells and agents count
#                 the background work on its screen. last_activity is the
#                 transcript's newest write in epoch seconds, 0 when unknown.
#   --id ID       with --json: only that session, without working out the
#                 state of every other one (a poller asks this every few
#                 seconds; the full list takes several).
#   --state S     only sessions in state S; without --long or --json, prints
#                 the ids one per line, ready to hand to `tower restore`
#   --done        only sessions marked done (#186); combines like --state
#   --not-done    only the others, as --state dormant --not-done: what to
#                 start again, without those Tower stopped (#271)
#   --group G     only the sessions in group G (name or id); like --state
# A bare FORMAT word (raw, pretty) keeps the old behaviour; `json` is the
# same as --json.
format=""
long=0
json=0
only_id=""
want_state=""
want_done=0
want_group=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --long | -l) long=1 ;;
        --json | json) json=1 ;;
        --state)
            [[ $# -ge 2 ]] || {
                handle_error "--state needs a state"
                exit 2
            }
            want_state="$2"
            shift
            ;;
        --state=*) want_state="${1#--state=}" ;;
        --done) want_done=1 ;;
        --not-done) want_done=-1 ;;
        --group)
            [[ $# -ge 2 && -n "$2" ]] || {
                handle_error "--group needs a group name or id"
                exit 2
            }
            want_group="$2"
            shift
            ;;
        --id)
            [[ $# -ge 2 ]] || {
                handle_error "--id needs a session id"
                exit 2
            }
            only_id="$2"
            shift
            ;;
        *) format="$1" ;;
    esac
    shift
done

if [[ -n "$want_state" ]]; then
    case "$want_state" in
        busy | active | starting | dormant | external | dead | lost) ;;
        *)
            handle_error "Unknown state: $want_state (expected busy, active, starting, dormant, external, dead or lost)"
            exit 2
            ;;
    esac
fi

# Loaded once for every row; group_resolve loads the groups itself.
if [[ -n "$want_group" ]]; then
    group_resolve "$want_group" || exit 1
    want_group="$GROUP_ID"
else
    groups_load
fi

# One --long line. Every field is single-line: a tab or newline inside a
# name or title would split it, so both become a space.
_long_line() {
    local session_id="$1" state="$2" claude_id name="" title="" dir="" jsonl=""
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    # Through the build's memo, as _json_line.
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"
    load_metadata "$session_id" 2>/dev/null && name="$META_SESSION_NAME"
    _memo_title "$claude_id" && title="$MEMO_TITLE"
    if _memo_jsonl "$claude_id"; then
        jsonl="$MEMO_JSONL"
        _memo_cwd "$jsonl" && dir="$MEMO_CWD"
    fi
    [[ -z "$dir" ]] && dir="${META_LAUNCH_DIR:-}"
    name="${name//[$'\t\n']/ }"
    title="${title//[$'\t\n']/ }"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$session_id" "$state" "$name" "$title" "$dir" "$jsonl"
}

if [[ -n "$only_id" ]] && ((!json)); then
    handle_error "--id works with --json only"
    exit 2
fi
if [[ -n "$only_id" ]] && { [[ -n "$want_state$want_group" ]] || ((want_done)); }; then
    handle_error "--id cannot be combined with --state, --done, --not-done or --group"
    exit 2
fi

if ((long && json)); then
    handle_error "--long and --json cannot be combined"
    exit 2
fi

# One --json object, on one line.
_json_line() {
    local session_id="$1" state="$2" claude_id name="" title="" dir="" jsonl="" wait="" activity=0
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    # Through the build's memo (lib/list-snapshot.sh), bare: each $(...) is a
    # fork, and this runs for every session.
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"
    load_metadata "$session_id" 2>/dev/null && name="$META_SESSION_NAME"
    _memo_title "$claude_id" && title="$MEMO_TITLE"
    if _memo_jsonl "$claude_id"; then
        jsonl="$MEMO_JSONL"
        _memo_cwd "$jsonl" && dir="$MEMO_CWD"
        if _memo_activity "$jsonl"; then activity="$MEMO_ACTIVITY"; else activity=0; fi
    fi
    [[ -z "$dir" ]] && dir="${META_LAUNCH_DIR:-}"
    [[ "$activity" =~ ^[0-9]+$ ]] || activity=0
    case "$state" in
        busy | active | starting | external)
            _wait_state_set "$session_id" 2>/dev/null
            wait="$WAIT_KIND"
            ;;
    esac
    # Bare call: it answers in globals.
    session_attention "$session_id" "$state"
    local shared="" done=false done_at=0 summary="" held=""
    # Asked only of a row that shares: the answer costs a fork.
    is_conversation_shared "$session_id" && shared=$(shared_conversation_with "$session_id")
    if session_done_current "$session_id"; then
        done=true
        done_at=$(session_done_at "$session_id")
        [[ "$done_at" =~ ^[0-9]+$ ]] || done_at=0
        summary=$(session_done_summary "$session_id") || summary=""
        case "$state" in
            dormant | dead | lost) ;;
            *) if rest_read "$session_id"; then held="$REST_WHY"; fi ;;
        esac
    fi
    # The project it is listed under: a worktree's repository.
    local project=""
    _session_cwd_set "$session_id"
    if [[ -n "$SESSION_CWD" ]] && _memo_project_root "$SESSION_CWD"; then project="$MEMO_PROOT"; fi
    local group="" gid="" conductor=false
    if group_of_set "$session_id"; then
        gid="$GROUP_OF"
        group="${TOWER_GROUP_NAME[$gid]}"
        if [[ "${TOWER_GROUP_CONDUCTOR[$gid]}" == "$session_id" ]]; then conductor=true; fi
    fi
    local prof="$PROFILE_CLAUDE"
    profile_of_set "$session_id" && prof="$PROFILE_OF"
    local -a q=()
    local v
    for v in "$session_id" "$state" "$wait" "$name" "$title" "$dir" "$jsonl" "$ATTENTION" "$shared" "$summary" "$group" "$gid" "$project" "$prof" "$held"; do
        _json_str_set "$v"
        q+=("$JSON_STR")
    done
    printf '{"id":%s,"state":%s,"wait":%s,"name":%s,"title":%s,"dir":%s,"transcript":%s,"last_activity":%s,"attention":%s,"shells":%s,"agents":%s,"shares_conversation_with":%s,"done":%s,"done_at":%s,"summary":%s,"group":%s,"group_id":%s,"conductor":%s,"project":%s,"hooks":%s,"profile":%s,"held":%s}' \
        "${q[0]}" "${q[1]}" "${q[2]}" \
        "${q[3]}" "${q[4]}" "${q[5]}" \
        "${q[6]}" "$activity" "${q[7]}" \
        "${ATTENTION_SHELLS:-0}" "${ATTENTION_AGENTS:-0}" "${q[8]}" \
        "$done" "$done_at" "${q[9]}" "${q[10]}" "${q[11]}" "$conductor" "${q[12]}" "$ATTENTION_HOOKED" "${q[13]}" "${q[14]}"
}

# The plain --json is kept for a few seconds and handed to every caller in
# that time (#170, #207): Aquarium and the MCP server both poll it, and each
# call worked the whole list out again, several seconds of CPU apiece.
# 10 s, not 3 (#226): Aquarium asks 1.5 s after each answer, so a 3 s cache
# had it rebuild every other call; 10 s matches the Navigator's own gap.
# CLAUDE_TOWER_LIST_JSON_TTL seconds after the build finished, 0 to always
# build. A change to the registry (a session added, renamed, removed, marked
# done) touches the metadata directory; one made after the build started
# reads newer than the cache file, whose mtime is set to that start, and the
# next call builds afresh.
LIST_JSON_TTL="${CLAUDE_TOWER_LIST_JSON_TTL:-10}"
[[ "$LIST_JSON_TTL" =~ ^[0-9]+$ ]] || LIST_JSON_TTL=10
list_json_cache="${TOWER_NAV_STATE_DIR:-/tmp/claude-tower}/list-json.cache"
# Which sessions the answer is about: a probe pointed at another socket or
# registry but at the default state directory must not answer for the real
# one, nor be answered by it.
list_json_key="${TOWER_SESSION_SOCKET:-}|${TOWER_METADATA_DIR:-}"

_list_now() {
    if [[ -n "${EPOCHSECONDS:-}" ]]; then echo "$EPOCHSECONDS"; else date +%s; fi
}

# Print the cached array and succeed when it answers for this call: the same
# sessions, built after the registry last changed, finished at most TTL
# seconds ago.
_serve_list_json_cache() {
    local f="$list_json_cache" head key body done_at
    [[ -s "$f" ]] || return 1
    [[ -d "$TOWER_METADATA_DIR" && "$TOWER_METADATA_DIR" -nt "$f" ]] && return 1
    { IFS= read -r head && IFS= read -r key; } <"$f" || return 1
    [[ "$key" == "$list_json_key" ]] || return 1
    done_at="${head#* }"
    [[ "$done_at" =~ ^[0-9]+$ ]] || return 1
    (($(_list_now) - done_at <= LIST_JSON_TTL)) || return 1
    IFS= read -r -d '' body <"$f" || true
    # An offset, not ${body#*$'\n'}: see live_claude_id.
    printf '%s' "${body:${#head}+${#key}+2}"
    return 0
}

if ((json)) && [[ -z "$only_id$want_state$want_group" ]] && ((!want_done && LIST_JSON_TTL > 0)); then
    _serve_list_json_cache && exit 0
    list_json_started=$(_list_now)
    mkdir -p "${list_json_cache%/*}" 2>/dev/null || true
    # Built by this same script with the cache off, into a file published
    # by rename, so a reader never sees half an array.
    list_json_tmp="${list_json_cache}.$$"
    # The build looks up each project's repository and may create this file.
    # A new entry in the directory would read as a change made meanwhile.
    [[ -e "$TOWER_WORKTREE_ROOTS_FILE" ]] || : >>"$TOWER_WORKTREE_ROOTS_FILE"
    # Its mtime is the build's start, to the nanosecond: the cache file
    # takes it, and a registry change after it reads newer.
    : >"$list_json_tmp.start" 2>/dev/null || true
    if CLAUDE_TOWER_LIST_JSON_TTL=0 "${BASH:-bash}" "$0" --json >"$list_json_tmp.body" 2>/dev/null; then
        # Cached only when every step works; the answer goes out either way,
        # and is not built a second time.
        if { printf '%s %s\n%s\n' "$list_json_started" "$(_list_now)" "$list_json_key" &&
            cat "$list_json_tmp.body"; } >"$list_json_tmp" 2>/dev/null &&
            touch -r "$list_json_tmp.start" "$list_json_tmp" 2>/dev/null; then
            mv -f "$list_json_tmp" "$list_json_cache" 2>/dev/null || rm -f "$list_json_tmp"
        else
            rm -f "$list_json_tmp"
        fi
        cat "$list_json_tmp.body"
        rm -f "$list_json_tmp.body" "$list_json_tmp.start"
        exit 0
    fi
    rm -f "$list_json_tmp" "$list_json_tmp.body" "$list_json_tmp.start" 2>/dev/null
    # The cached build failed: build here as before, errors and all.
fi

if ((long || json || want_done)) || [[ -n "$want_state$want_group" ]]; then
    # Follow /clear'd sessions to the conversation their pane runs now, as
    # the Navigator does; without the map live_claude_id falls back to the
    # live_id the Navigator last recorded, stale when it is not running.
    # Called bare, not in $(...): it sets globals.
    build_live_id_map
    # The whole list reads every session and its pane in one tmux process
    # (lib/list-snapshot.sh); one session is cheaper asked directly.
    if [[ -z "$only_id" ]]; then
        tower_snapshot_take
        tower_memo_prefill
    fi
    if [[ -n "$only_id" ]]; then
        if ! only_id=$(ensure_tower_prefix "$only_id"); then
            handle_error "Invalid session id"
            exit 2
        fi
        # Exact match only: get_display_state asks tmux without "=", and
        # tmux would resolve a cut-short id to another session.
        state=""
        if session_tmux has-session -t "=$only_id" 2>/dev/null || has_metadata "$only_id"; then
            state=$(get_display_state "$only_id")
        fi
        if [[ -z "$state" ]]; then
            handle_error "Session not found: $only_id"
            exit 1
        fi
        echo "["
        _json_line "$only_id" "$state"
        echo
        echo "]"
        exit 0
    fi
    ((json)) && echo "["
    first=1
    while IFS=':' read -r session_id state; do
        [[ -z "$session_id" ]] && continue
        [[ -n "$want_state" && "$state" != "$want_state" ]] && continue
        if [[ -n "$want_group" ]]; then
            group_of_set "$session_id" || continue
            [[ "$GROUP_OF" == "$want_group" ]] || continue
        fi
        if ((want_done == 1)) && ! session_done_current "$session_id"; then continue; fi
        if ((want_done == -1)) && session_done_current "$session_id"; then continue; fi
        if ((json)); then
            ((first)) || echo ","
            first=0
            _json_line "$session_id" "$state"
        elif ((long)); then
            _long_line "$session_id" "$state"
        else
            printf '%s\n' "$session_id"
        fi
    done < <(list_all_sessions)
    if ((json)); then
        ((first)) || echo
        echo "]"
    fi
    exit 0
fi

format="${format:-raw}"

case "$format" in
    raw | --raw)
        list_all_sessions
        ;;
    pretty | --pretty)
        while IFS=':' read -r session_id state; do
            [[ -z "$session_id" ]] && continue

            state_icon=$(get_state_icon "$state")
            session_done_current "$session_id" && state_icon="$ICON_STATE_DONE"
            display_name="${session_id#tower_}"

            printf "%s %-25s\n" "$state_icon" "$display_name"
        done < <(list_all_sessions)
        ;;
    *)
        handle_error "Unknown format: $format"
        exit 1
        ;;
esac
