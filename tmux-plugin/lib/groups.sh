#!/usr/bin/env bash
# groups.sh - Groups of sessions, and which session conducts each (#239).
#
# A group is a set of sessions working towards one result. It is not a
# project: one project can hold several groups and one group can span
# projects. A session is in one group at most; a group has one conductor at
# most, always one of its own sessions. Tower records those two facts and
# nothing about what a conductor does. Sourced by common.sh.
#
# On disk, in the metadata directory:
#   groups.list     one group per line, by name: <gid>\t<conductor id or ->\t<name>
#   <id>.group      the gid of the group session <id> is in
#   <gid>.notices   finished sessions the conductor has not been told about
#                   (lib/group-notices.sh)
# A .group file naming a group that is gone means "in no group". Only this
# file writes the first two, under one lock and by rename, so a reader never
# needs the lock.

TOWER_GROUPS_FILE="${TOWER_METADATA_DIR}/groups.list"

# -g: a test sources common.sh from inside a function.
declare -ga TOWER_GROUP_IDS=()
declare -gA TOWER_GROUP_NAME=() TOWER_GROUP_CONDUCTOR=()

# --- reading (no forks: the Navigator calls these on every refresh) ----------

# Read every group into the globals above. A conductor whose registry entry
# is gone counts as none. Call it bare.
groups_load() {
    local line gid rest conductor
    TOWER_GROUP_IDS=()
    TOWER_GROUP_NAME=()
    TOWER_GROUP_CONDUCTOR=()
    [[ -s "$TOWER_GROUPS_FILE" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        # Split by hand: tab is IFS whitespace, so read would merge an empty field.
        gid="${line%%$'\t'*}"
        rest="${line#*$'\t'}"
        [[ "$gid" =~ ^g_[0-9a-f]{8}$ && "$rest" == *$'\t'* ]] || continue
        conductor="${rest%%$'\t'*}"
        if [[ "$conductor" != tower_* || ! -f "${TOWER_METADATA_DIR}/${conductor}.meta" ]]; then
            conductor=""
        fi
        TOWER_GROUP_IDS+=("$gid")
        TOWER_GROUP_NAME[$gid]="${rest#*$'\t'}"
        TOWER_GROUP_CONDUCTOR[$gid]="$conductor"
    done <"$TOWER_GROUPS_FILE"
    return 0
}

# The group session $1 is in, into GROUP_OF ("" and failure when none).
# After groups_load. Call it bare.
GROUP_OF=""
group_of_set() {
    local gid="" file="${TOWER_METADATA_DIR}/${1}.group"
    GROUP_OF=""
    [[ -f "$file" ]] || return 1
    IFS= read -r gid <"$file" 2>/dev/null || true
    [[ -n "$gid" && -n "${TOWER_GROUP_NAME[$gid]+x}" ]] || return 1
    GROUP_OF="$gid"
}

# The group session $1 conducts, into GROUP_LED ("" and failure when none).
# After groups_load. Call it bare.
GROUP_LED=""
group_led_set() {
    local gid
    GROUP_LED=""
    for gid in "${TOWER_GROUP_IDS[@]}"; do
        if [[ "${TOWER_GROUP_CONDUCTOR[$gid]}" == "$1" ]]; then
            GROUP_LED="$gid"
            return 0
        fi
    done
    return 1
}

# The group a person means by $1, an id or a name, into GROUP_ID. Loads the
# groups. Says what is wrong and fails when there is none. Call it bare.
GROUP_ID=""
group_resolve() {
    local gid
    GROUP_ID=""
    groups_load
    for gid in "${TOWER_GROUP_IDS[@]}"; do
        if [[ "$gid" == "$1" || "${TOWER_GROUP_NAME[$gid]}" == "$1" ]]; then
            GROUP_ID="$gid"
            return 0
        fi
    done
    handle_error "No such group: ${1:-<empty>} (see 'tower group list')"
    return 1
}

# The registered sessions of group $1, conductor first, into GROUP_MEMBERS.
# After groups_load. Call it bare.
declare -ga GROUP_MEMBERS=()
group_members_set() {
    local file id gid lead="${TOWER_GROUP_CONDUCTOR[$1]:-}"
    GROUP_MEMBERS=()
    if [[ -n "$lead" ]]; then GROUP_MEMBERS+=("$lead"); fi
    for file in "$TOWER_METADATA_DIR"/*.group; do
        [[ -f "$file" ]] || continue
        gid=""
        IFS= read -r gid <"$file" 2>/dev/null || true
        [[ "$gid" == "$1" ]] || continue
        id="${file##*/}"
        id="${id%.group}"
        [[ "$id" != "$lead" && -f "${TOWER_METADATA_DIR}/${id}.meta" ]] || continue
        GROUP_MEMBERS+=("$id")
    done
    return 0
}

# --- writing -----------------------------------------------------------------

# Run "$@" holding the groups' lock, in a subshell (what it prints and its
# exit code come back, globals do not).
_with_groups_lock() {
    ensure_metadata_dir
    if command -v flock >/dev/null 2>&1; then
        (
            flock -w 5 9 || {
                handle_error "The group list is locked by another process; try again"
                exit 1
            }
            "$@"
        ) 9>"${TOWER_GROUPS_FILE}.lock"
    else
        ("$@")
    fi
}

# Write the loaded groups back, by name.
_groups_store() {
    local gid tmp="${TOWER_GROUPS_FILE}.${BASHPID}"
    if {
        for gid in "${TOWER_GROUP_IDS[@]}"; do
            printf '%s\t%s\t%s\n' "$gid" "${TOWER_GROUP_CONDUCTOR[$gid]:--}" "${TOWER_GROUP_NAME[$gid]}"
        done | LC_ALL=C sort -t $'\t' -k 3
    } >"$tmp" 2>/dev/null && mv -f "$tmp" "$TOWER_GROUPS_FILE"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    handle_error "Could not write $TOWER_GROUPS_FILE"
    return 1
}

# Put session $2 in group $1 ("" = in none). A conductor that moves away
# stops conducting. Changes the loaded groups; the caller stores them.
_group_place() {
    local gid="$1" id="$2" other file tmp
    file="${TOWER_METADATA_DIR}/${id}.group"
    for other in "${TOWER_GROUP_IDS[@]}"; do
        if [[ "$other" != "$gid" && "${TOWER_GROUP_CONDUCTOR[$other]}" == "$id" ]]; then
            TOWER_GROUP_CONDUCTOR[$other]=""
        fi
    done
    if [[ -z "$gid" ]]; then
        rm -f "$file"
        return 0
    fi
    tmp="${file}.${BASHPID}"
    if printf '%s\n' "$gid" >"$tmp" 2>/dev/null && mv -f "$tmp" "$file"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    handle_error "Could not write $file"
    return 1
}

# A group name as it is stored, into GROUP_CLEAN: one line, no control
# characters, no space around it. Refuses an empty one, and one that would
# read as an option or as another group's id. Call it bare.
GROUP_CLEAN=""
_group_clean_name() {
    local s="$1"
    s="${s//[$'\x01'-$'\x1f'$'\x7f']/ }"
    s="${s#"${s%%[! ]*}"}"
    s="${s%"${s##*[! ]}"}"
    GROUP_CLEAN="$s"
    if [[ -z "$s" ]]; then
        handle_error "A group needs a name"
        return 1
    fi
    if [[ "$s" == -* || "$s" =~ ^g_[0-9a-f]{8}$ ]]; then
        handle_error "Not a usable group name: $s"
        return 1
    fi
}

_group_name_free() {
    local gid
    for gid in "${TOWER_GROUP_IDS[@]}"; do
        if [[ "$gid" != "${2:-}" && "${TOWER_GROUP_NAME[$gid]}" == "$1" ]]; then
            handle_error "A group is already named $1 ($gid)"
            return 1
        fi
    done
}

_group_needs_session() {
    has_metadata "$1" && return 0
    handle_error "Session not registered: $1"
    return 1
}

_group_exists() {
    [[ -n "$1" && -n "${TOWER_GROUP_NAME[$1]+x}" ]] && return 0
    handle_error "No such group: $1"
    return 1
}

_group_create() {
    local name="$1" conductor="$2" gid
    groups_load
    _group_name_free "$name" || return 1
    if [[ -n "$conductor" ]]; then _group_needs_session "$conductor" || return 1; fi
    while :; do
        gid=$(generate_uuid) || return 1
        gid="g_${gid:0:8}"
        [[ -n "${TOWER_GROUP_NAME[$gid]+x}" ]] || break
    done
    TOWER_GROUP_IDS+=("$gid")
    TOWER_GROUP_NAME[$gid]="$name"
    TOWER_GROUP_CONDUCTOR[$gid]="$conductor"
    # The group first: a .group file must not name one that does not exist yet.
    _groups_store || return 1
    if [[ -n "$conductor" ]]; then
        _group_place "$gid" "$conductor" && _groups_store || return 1
    fi
    printf '%s\n' "$gid"
}

_group_rename() {
    groups_load
    _group_exists "$1" || return 1
    _group_name_free "$2" "$1" || return 1
    TOWER_GROUP_NAME[$1]="$2"
    _groups_store
}

_group_remove() {
    local gid="$1" force="$2" id i
    groups_load
    _group_exists "$gid" || return 1
    group_members_set "$gid"
    if ((${#GROUP_MEMBERS[@]} > 0)) && [[ "$force" != force ]]; then
        handle_error "${#GROUP_MEMBERS[@]} session(s) in ${TOWER_GROUP_NAME[$gid]}: move or delete them first, or pass --force to leave them in no group"
        return 1
    fi
    for i in "${!TOWER_GROUP_IDS[@]}"; do
        if [[ "${TOWER_GROUP_IDS[$i]}" == "$gid" ]]; then unset "TOWER_GROUP_IDS[$i]"; fi
    done
    _groups_store || return 1
    for id in "${GROUP_MEMBERS[@]}"; do
        rm -f "${TOWER_METADATA_DIR}/${id}.group"
    done
    rm -f "${TOWER_METADATA_DIR}/${gid}.notices"
    # The group's default profile record goes with it (#264).
    profile_group_default_clear "$gid"
}

_group_join() {
    groups_load
    _group_exists "$1" || return 1
    _group_needs_session "$2" || return 1
    _group_place "$1" "$2" && _groups_store
}

_group_leave() {
    groups_load
    _group_needs_session "$1" || return 1
    _group_place "" "$1" && _groups_store
}

_group_set_conductor() {
    local gid="$1" id="$2"
    groups_load
    _group_exists "$gid" || return 1
    if [[ -n "$id" ]]; then
        _group_needs_session "$id" || return 1
        _group_place "$gid" "$id" || return 1
    fi
    TOWER_GROUP_CONDUCTOR[$gid]="$id"
    _groups_store
}

_group_forget() {
    groups_load
    _group_place "" "$1" && _groups_store
}

# group_create NAME [CONDUCTOR]: prints the new group's id.
group_create() {
    _group_clean_name "$1" || return 1
    _with_groups_lock _group_create "$GROUP_CLEAN" "${2:-}"
}

# group_rename GID NAME
group_rename() {
    _group_clean_name "$2" || return 1
    _with_groups_lock _group_rename "$1" "$GROUP_CLEAN"
}

# group_remove GID [force]: its sessions stay, in no group.
group_remove() { _with_groups_lock _group_remove "$1" "${2:-}"; }

# group_join GID SESSION / group_leave SESSION
group_join() { _with_groups_lock _group_join "$1" "$2"; }
group_leave() { _with_groups_lock _group_leave "$1"; }

# group_set_conductor GID SESSION ("" = none). The one before stays in the group.
group_set_conductor() {
    _with_groups_lock _group_set_conductor "$1" "$2" || return 1
    if [[ -n "$2" ]]; then group_notices_start "$1"; fi
}

# A deleted session leaves its group and its role (delete_metadata).
group_forget_session() {
    [[ -f "${TOWER_METADATA_DIR}/${1}.group" ]] || return 0
    _with_groups_lock _group_forget "$1"
}

# A copy works beside its source: same group, never the conductor.
group_inherit() {
    groups_load
    group_of_set "$1" || return 0
    group_join "$GROUP_OF" "$2"
}

# --- which group a new session goes into ---------------------------------------
# Decided before anything is created, so a mistyped group leaves nothing behind.

NEW_GROUP="" NEW_CONDUCTOR=0

# group_choose_new GROUP NO_GROUP CONDUCTOR: GROUP as given ("" = not given),
# the others 0 or 1. Without either, a session a conductor starts joins the
# conductor's group. Call it bare.
group_choose_new() {
    local want="$1" none="$2" caller
    NEW_GROUP=""
    NEW_CONDUCTOR="$3"
    if [[ -n "$want" ]]; then
        group_resolve "$want" || return 1
        NEW_GROUP="$GROUP_ID"
        return 0
    fi
    ((none)) && return 0
    [[ -s "$TOWER_GROUPS_FILE" ]] || return 0
    caller=$(current_tower_session) || return 0
    groups_load
    if group_led_set "$caller"; then NEW_GROUP="$GROUP_LED"; fi
    return 0
}

# Put the new session $1 where group_choose_new decided. The session is
# running by now, so a failure is a warning.
group_place_new() {
    [[ -n "$NEW_GROUP" ]] || return 0
    if ((NEW_CONDUCTOR)); then
        group_set_conductor "$NEW_GROUP" "$1" && return 0
    else
        group_join "$NEW_GROUP" "$1" && return 0
    fi
    handle_warning "The session started, but is not in the group"
    return 0
}
