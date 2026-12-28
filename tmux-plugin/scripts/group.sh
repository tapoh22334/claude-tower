#!/usr/bin/env bash
# group.sh - tower group: put sessions in groups and name each group's
# conductor (#239).
#
# GROUP is a group's name or id, SESSION a session's id or its name. Without --session, join, leave and conductor
# act on the Tower session this runs in, as tower rename does. On success the
# group's id is the only thing on stdout (leave: the session's; list: the
# list). Exit 2 for a usage error, 1 when the group or the session does not
# exist or the name is taken; nothing is changed then. Never asks a question.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="group.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    cat >&2 <<'EOF'
Usage: tower group new <name> [--conductor <session>]
       tower group list [--json]
       tower group rename <group> <new name>
       tower group rm <group> [--force]
       tower group join <group> [--session <session>]
       tower group leave [--session <session>]
       tower group conductor <group> [--session <session> | --clear]
       tower group profile <group> <name>
       tower group profile <group> --clear
<group> and <session> are an id or a name.
EOF
}

_usage_error() {
    handle_error "$1"
    usage
    exit 2
}

ACTION="${1:-}"
[[ $# -gt 0 ]] && shift
case "$ACTION" in
    new | list | rename | rm | join | leave | conductor | profile) ;;
    -h | --help)
        usage
        exit 0
        ;;
    *) _usage_error "Unknown group subcommand: ${ACTION:-<none>}" ;;
esac

ARGS=()
SESSION="" CONDUCTOR="" JSON=0 FORCE="" CLEAR=0
while [[ $# -gt 0 ]]; do
    case "$ACTION $1" in
        "$ACTION -h" | "$ACTION --help")
            usage
            exit 0
            ;;
        "new --conductor")
            [[ -n "${2:-}" ]] || _usage_error "$1 needs a session id"
            CONDUCTOR="$2"
            shift
            ;;
        "join --session" | "leave --session" | "conductor --session")
            [[ -n "${2:-}" ]] || _usage_error "$1 needs a session id"
            SESSION="$2"
            shift
            ;;
        "list --json") JSON=1 ;;
        "rm --force") FORCE=force ;;
        "conductor --clear") CLEAR=1 ;;
        "profile --clear") CLEAR=1 ;;
        "$ACTION -"*) _usage_error "Unknown option: $1" ;;
        *) ARGS+=("$1") ;;
    esac
    shift
done

want=1
case "$ACTION" in
    list | leave) want=0 ;;
    rename) want=2 ;;
    profile) want=$((CLEAR ? 1 : 2)) ;;
esac
((${#ARGS[@]} == want)) || _usage_error "tower group $ACTION takes $want argument(s), quoted when they hold spaces"
if ((CLEAR)) && [[ -n "$SESSION" ]]; then _usage_error "--clear and --session cannot be combined"; fi

# The one session named $1, into SID. Fails when none is; two are an error.
_session_named() {
    local f id n=0 META_SESSION_NAME META_CREATED_AT META_LAUNCH_DIR META_LIVE_ID
    for f in "$TOWER_METADATA_DIR"/tower_*.meta; do
        [[ -e "$f" ]] || continue
        id="${f##*/}"
        id="${id%.meta}"
        META_SESSION_NAME=""
        load_metadata "$id" 2>/dev/null || continue
        if [[ "$META_SESSION_NAME" == "$1" ]]; then
            SID="$id"
            n=$((n + 1))
        fi
    done
    if ((n > 1)); then
        SID=""
        handle_error "$n sessions are named $1: give the id (see 'tower list')"
        exit 1
    fi
    ((n == 1))
}

# A registered session, given by id or by name, into SID.
SID=""
_session_set() {
    if SID=$(ensure_tower_prefix "$1" 2>/dev/null) && has_metadata "$SID"; then return 0; fi
    if _session_named "$1"; then return 0; fi
    if ! SID=$(ensure_tower_prefix "$1"); then
        handle_error "Invalid session id: $1"
        exit 2
    fi
    if ! has_metadata "$SID"; then
        handle_error "Session not registered: $SID"
        exit 1
    fi
}

_target_session_set() {
    if [[ -z "$SESSION" ]] && ! SESSION=$(current_tower_session); then
        handle_error "Not inside a Tower session: use --session <id> (see 'tower list')"
        exit 2
    fi
    _session_set "$SESSION"
}

_json_text() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '"%s"' "$s"
}

list_groups() {
    local gid id sep="" inner lead META_SESSION_NAME META_CREATED_AT META_LAUNCH_DIR META_LIVE_ID
    groups_load
    if ((JSON)); then printf '['; fi
    for gid in "${TOWER_GROUP_IDS[@]}"; do
        group_members_set "$gid"
        lead="${TOWER_GROUP_CONDUCTOR[$gid]}"
        if ((JSON)); then
            printf '%s{"id":"%s","name":%s,"conductor":"%s","sessions":[' "$sep" "$gid" \
                "$(_json_text "${TOWER_GROUP_NAME[$gid]}")" "$lead"
            inner=""
            for id in "${GROUP_MEMBERS[@]}"; do
                printf '%s"%s"' "$inner" "$id"
                inner=","
            done
            printf ']}'
            sep=","
        else
            if [[ -n "$lead" ]]; then
                META_SESSION_NAME=""
                load_metadata "$lead" 2>/dev/null
                lead+="${META_SESSION_NAME:+ ($META_SESSION_NAME)}"
            fi
            printf '%s\t%s\t%s\t%s\n' "${TOWER_GROUP_NAME[$gid]}" "$gid" "${lead:--}" "${#GROUP_MEMBERS[@]}"
        fi
    done
    if ((JSON)); then printf ']\n'; fi
}

case "$ACTION" in
    list) list_groups ;;
    new)
        if [[ -n "$CONDUCTOR" ]]; then _session_set "$CONDUCTOR"; fi
        group_create "${ARGS[0]}" "$SID" || exit 1
        ;;
    leave)
        _target_session_set
        group_leave "$SID" || exit 1
        echo "$SID"
        ;;
    *)
        group_resolve "${ARGS[0]}" || exit 1
        gid="$GROUP_ID"
        case "$ACTION" in
            rename) group_rename "$gid" "${ARGS[1]}" || exit 1 ;;
            rm) group_remove "$gid" "$FORCE" || exit 1 ;;
            join)
                _target_session_set
                group_join "$gid" "$SID" || exit 1
                ;;
            conductor)
                if ((!CLEAR)); then _target_session_set; fi
                group_set_conductor "$gid" "$SID" || exit 1
                ;;
            profile)
                if ((CLEAR)); then
                    profile_group_default_clear "$gid"
                else
                    profile_group_default_write "$gid" "${ARGS[1]}" || { handle_error "$PROFILE_ERR"; exit 1; }
                fi
                ;;
        esac
        echo "$gid"
        ;;
esac
