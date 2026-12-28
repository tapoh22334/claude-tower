#!/usr/bin/env bash
# shellcheck shell=bash
# profiles.sh - Session profiles: named sets of environment variables for
# Claude Code (value/012-provider-profiles).
#
# A profile is a file ${CLAUDE_TOWER_PROFILE_DIR:-$HOME/.claude-tower/profiles}/<name>.env
# with one KEY=VALUE per line. The name `claude` is reserved: it has no file
# and sets no variable. Only scripts/profile-exec.sh ever reads the *values*;
# every other caller asks whether a definition is readable and what its
# endpoint/model are, never the keys themselves.
#
# Deliberately standalone (no common.sh): scripts/ask-exec.sh sources this
# file without sourcing common.sh. It is safe under `set -euo pipefail`.

[[ -n "${_TOWER_PROFILES_LOADED:-}" ]] && return 0
_TOWER_PROFILES_LOADED=1

TOWER_PROFILE_DIR="${CLAUDE_TOWER_PROFILE_DIR:-$HOME/.claude-tower/profiles}"
readonly PROFILE_CLAUDE="claude"
# Stands for a recorded name that is empty, unreadable or not a name. It is
# never usable (profile_load refuses it), so a damaged record stops a start
# instead of quietly meaning claude.
readonly PROFILE_DAMAGED="?"

# Where a session's chosen profile is remembered, next to its metadata.
TOWER_PROFILE_META_DIR="${TOWER_METADATA_DIR:-$HOME/.claude-tower/metadata}"

# The wrapper the pane runs for a non-claude profile. One lookup at source
# time; the pane command is typed into a shell, so the path is %q-quoted by
# the caller (profile_launch_cmd).
TOWER_PROFILE_EXEC="$(cd "${BASH_SOURCE[0]%/*}/../scripts" 2>/dev/null && pwd)/profile-exec.sh"

# Valid profile names: lowercase letters, digits, '-' and '_', 1 to 16 chars.
profile_name_valid() { [[ "$1" =~ ^[a-z0-9_-]{1,16}$ ]]; }

# The definition file of profile $1 ("" for claude, whose definition is empty).
profile_file() {
    [[ "$1" == "$PROFILE_CLAUDE" ]] && return 0
    printf '%s/%s.env\n' "$TOWER_PROFILE_DIR" "$1"
}

# Read the name recorded in file $1 into PROFILE_RECORDED. 1 when there is no
# such file; a file that holds no valid name gives PROFILE_DAMAGED. No fork.
PROFILE_RECORDED=""
_profile_recorded_set() {
    PROFILE_RECORDED=""
    [[ -e "$1" ]] || return 1
    # A last line without a newline makes read return 1 with the name read.
    { IFS= read -r PROFILE_RECORDED <"$1" || true; } 2>/dev/null
    PROFILE_RECORDED="${PROFILE_RECORDED//[[:space:]]/}"
    profile_name_valid "$PROFILE_RECORDED" || PROFILE_RECORDED="$PROFILE_DAMAGED"
    return 0
}

# Secret-like variables may only take their value from a file (REQ-012-003).
_profile_secret_suffix() {
    case "$1" in
        *_KEY | *_TOKEN | *_SECRET | *_PASSWORD) return 0 ;;
        ANTHROPIC_CUSTOM_HEADERS | AWS_BEARER_TOKEN_*) return 0 ;;
        *) return 1 ;;
    esac
}

# The values `profile list` prints; a file's content must not end up in them.
_profile_shown_var() {
    case "$1" in
        ANTHROPIC_BASE_URL | ANTHROPIC_*MODEL*) return 0 ;;
        *) return 1 ;;
    esac
}

# Load and check the definition of profile $1. On success the resolved
# key/value pairs are in the parallel arrays PROFILE_VARS_NAMES /
# PROFILE_VARS_VALUES (@file: content trimmed, empty values dropped). On
# failure returns 1 with PROFILE_ERR holding a reason that names the variable
# and the file, never a value.
#
# `claude` always succeeds with no variables.
PROFILE_ERR=""
declare -ga PROFILE_VARS_NAMES=()
declare -ga PROFILE_VARS_VALUES=()

profile_load() {
    local name="$1"
    PROFILE_ERR=""
    PROFILE_VARS_NAMES=()
    PROFILE_VARS_VALUES=()
    [[ -n "$name" ]] || { PROFILE_ERR="no profile name"; return 1; }
    [[ "$name" == "$PROFILE_CLAUDE" ]] && return 0
    if [[ "$name" == "$PROFILE_DAMAGED" ]]; then
        PROFILE_ERR="the recorded profile name is empty or damaged"
        return 1
    fi
    if ! profile_name_valid "$name"; then
        PROFILE_ERR="not a valid profile name: $name"
        return 1
    fi
    local file
    file=$(profile_file "$name")
    [[ -f "$file" ]] || { PROFILE_ERR="profile not found: $file"; return 1; }
    [[ -r "$file" ]] || { PROFILE_ERR="profile not readable: $file"; return 1; }

    local line key value src content n=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line="${line%$'\r'}"
        [[ -n "${line//[[:space:]]/}" ]] || continue
        [[ "${line#"${line%%[![:space:]]*}"}" == \#* ]] && continue
        key="${line%%=*}"
        [[ "$key" == "$line" ]] && { PROFILE_ERR="line $n is not KEY=VALUE in $file"; return 1; }
        value="${line#*=}"
        if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            # Not the text itself: a key pasted alone can hold a "=" too.
            PROFILE_ERR="line $n does not start with a variable name in $file"
            return 1
        fi
        if [[ "$value" == @file:* ]]; then
            if _profile_shown_var "$key"; then
                PROFILE_ERR="$key cannot come from a file, its value is shown on screen, in $file"
                return 1
            fi
            src="${value#@file:}"
            [[ -n "$src" ]] || { PROFILE_ERR="no file for $key in $file"; return 1; }
            src="${src/#\~/$HOME}"
            if [[ ! -f "$src" || ! -r "$src" ]]; then
                PROFILE_ERR="cannot read the file for $key in $file"
                return 1
            fi
            if ! content=$(cat -- "$src" 2>/dev/null); then
                PROFILE_ERR="cannot read the file for $key in $file"
                return 1
            fi
            content="${content#"${content%%[![:space:]]*}"}"
            content="${content%"${content##*[![:space:]]}"}"
            [[ -n "$content" ]] || { PROFILE_ERR="the file for $key in $file is empty"; return 1; }
            value="$content"
        elif [[ -z "$value" ]]; then
            continue
        elif _profile_secret_suffix "$key"; then
            PROFILE_ERR="write $key's value in a file (@file:<path>) in $file"
            return 1
        fi
        PROFILE_VARS_NAMES+=("$key")
        PROFILE_VARS_VALUES+=("$value")
    done <"$file"

    # Claude's login must not be sent to another endpoint (REQ-012-004).
    # ANTHROPIC_API_KEY does not prevent it: Claude Code asks before using
    # one, "No" is its default, and it then sends the login instead.
    if _profile_has_var ANTHROPIC_BASE_URL; then
        if _profile_has_var ANTHROPIC_API_KEY; then
            PROFILE_ERR="ANTHROPIC_BASE_URL needs ANTHROPIC_AUTH_TOKEN, not ANTHROPIC_API_KEY, in $file"
            return 1
        elif ! _profile_has_var ANTHROPIC_AUTH_TOKEN; then
            PROFILE_ERR="ANTHROPIC_BASE_URL without ANTHROPIC_AUTH_TOKEN in $file"
            return 1
        fi
    fi
    return 0
}

# profile_settings_ok DIR - after profile_load: would a Claude settings file
# that applies in DIR replace the endpoint or its credential? Claude Code sets
# a settings file's `env` over the environment it was started with, so another
# credential would go to the profile's endpoint, or its key to another one.
# 1 with PROFILE_ERR (variable and file, no value) when one does. A plain
# text search: it may refuse a file that only mentions the name in quotes.
profile_settings_ok() {
    local dir f hit
    local -a files=("${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" /etc/claude-code/managed-settings.json)
    PROFILE_ERR=""
    _profile_has_var ANTHROPIC_BASE_URL || return 0
    dir=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 0
    while [[ -n "$dir" ]]; do
        files+=("$dir/.claude/settings.json" "$dir/.claude/settings.local.json")
        dir="${dir%/*}"
    done
    for f in "${files[@]}"; do
        [[ -f "$f" && -r "$f" ]] || continue
        hit=$(grep -oE '"(ANTHROPIC_(BASE_URL|AUTH_TOKEN|API_KEY|CUSTOM_HEADERS)|CLAUDE_CODE_OAUTH_TOKEN|apiKeyHelper)"[[:space:]]*:' "$f" | head -n 1) || true
        if [[ -n "$hit" ]]; then
            hit="${hit#\"}"
            PROFILE_ERR="${hit%%\"*} in $f would replace the profile's"
            return 1
        fi
    done
    return 0
}

# The loaded endpoint as shown: without a user, a password or a query.
profile_endpoint() {
    local url
    url=$(profile_field ANTHROPIC_BASE_URL) || return 0
    url="${url%%[?#]*}"
    [[ "$url" =~ ^([A-Za-z]+://)[^/]*@(.*)$ ]] && url="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
    printf '%s\n' "$url"
}

# 0 when the loaded definition sets $1 (call after profile_load).
_profile_has_var() {
    local k
    for k in "${PROFILE_VARS_NAMES[@]}"; do
        [[ "$k" == "$1" ]] && return 0
    done
    return 1
}

# The resolved value of key $1 in the loaded definition ("" and failure when
# absent). Values other than an endpoint/model are secrets: do not print them.
profile_field() {
    local i
    for i in "${!PROFILE_VARS_NAMES[@]}"; do
        if [[ "${PROFILE_VARS_NAMES[$i]}" == "$1" ]]; then
            printf '%s' "${PROFILE_VARS_VALUES[$i]}"
            return 0
        fi
    done
    return 1
}

# ----------------------------------------------------------------------------
# Choosing a profile
# ----------------------------------------------------------------------------

# The whole-Tower default, into PROFILE_DEFAULT (claude when nothing is set).
PROFILE_DEFAULT="$PROFILE_CLAUDE"
profile_default_set() {
    PROFILE_DEFAULT="$PROFILE_CLAUDE"
    _profile_recorded_set "${TOWER_PROFILE_DIR}/default" || return 0
    PROFILE_DEFAULT="$PROFILE_RECORDED"
}

profile_default() {
    profile_default_set
    printf '%s\n' "$PROFILE_DEFAULT"
}

# Every profile name, claude first then the .env files by name, into
# PROFILE_NAMES. The Navigator's picker and `tower profile list` share this,
# so their numbering and order cannot drift apart.
declare -ga PROFILE_NAMES=()
profile_names_set() {
    local f name
    PROFILE_NAMES=("$PROFILE_CLAUDE")
    [[ -d "$TOWER_PROFILE_DIR" ]] || return 0
    for f in "$TOWER_PROFILE_DIR"/*.env; do
        [[ -f "$f" ]] || continue
        name="${f##*/}"
        name="${name%.env}"
        [[ "$name" == "$PROFILE_CLAUDE" ]] && continue
        [[ -n "$name" ]] || continue
        PROFILE_NAMES+=("$name")
    done
    if ((${#PROFILE_NAMES[@]} > 1)); then
        mapfile -t PROFILE_NAMES < <(printf '%s\n' "${PROFILE_NAMES[@]:1}" | LC_ALL=C sort)
        PROFILE_NAMES=("$PROFILE_CLAUDE" "${PROFILE_NAMES[@]}")
    fi
}

profile_default_write() {
    local name="$1" f="${TOWER_PROFILE_DIR}/default" tmp
    if ! profile_load "$name"; then
        PROFILE_ERR="cannot set the default: $PROFILE_ERR"
        return 1
    fi
    mkdir -p "$TOWER_PROFILE_DIR" 2>/dev/null || true
    tmp="${f}.$$"
    if printf '%s\n' "$name" >"$tmp" 2>/dev/null && mv -f "$tmp" "$f"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    PROFILE_ERR="could not write $f"
    return 1
}

# A group's default, into PROFILE_GROUP_DEFAULT ("" when none).
PROFILE_GROUP_DEFAULT=""
profile_group_default_set() {
    PROFILE_GROUP_DEFAULT=""
    _profile_recorded_set "${TOWER_PROFILE_DIR}/group-$1" || return 0
    PROFILE_GROUP_DEFAULT="$PROFILE_RECORDED"
}

profile_group_default() {
    profile_group_default_set "$1"
    printf '%s\n' "$PROFILE_GROUP_DEFAULT"
}

profile_group_default_write() {
    local gid="$1" name="$2"
    local f="${TOWER_PROFILE_DIR}/group-${gid}" tmp
    if ! profile_load "$name"; then
        PROFILE_ERR="cannot set the group default: $PROFILE_ERR"
        return 1
    fi
    mkdir -p "$TOWER_PROFILE_DIR" 2>/dev/null || true
    tmp="${f}.$$"
    if printf '%s\n' "$name" >"$tmp" 2>/dev/null && mv -f "$tmp" "$f"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    PROFILE_ERR="could not write $f"
    return 1
}

profile_group_default_clear() {
    rm -f "${TOWER_PROFILE_DIR}/group-$1" 2>/dev/null || true
}

# The profile a NEW session uses: an explicit name wins, then the group's
# default (not for a conductor), then the whole-Tower default, then claude.
profile_resolve_new() {
    local want="${1:-}" group="${2:-}" conductor="${3:-0}"
    if [[ -n "$want" ]]; then
        printf '%s\n' "$want"
        return 0
    fi
    if [[ -n "$group" ]] && ((!conductor)); then
        local gd
        gd=$(profile_group_default "$group")
        [[ -n "$gd" ]] && { printf '%s\n' "$gd"; return 0; }
    fi
    profile_default
}

# The profile for a new session from the caller's globals (TOWER_PROFILE_WANT,
# and NEW_GROUP / NEW_CONDUCTOR left by group_choose_new), into PROFILE_NEW.
PROFILE_NEW="$PROFILE_CLAUDE"
profile_new_set() {
    PROFILE_NEW=$(profile_resolve_new "${TOWER_PROFILE_WANT:-}" "${NEW_GROUP:-}" "${NEW_CONDUCTOR:-0}")
}

# ----------------------------------------------------------------------------
# The session attribute
# ----------------------------------------------------------------------------

# The profile a session is recorded to run with, into PROFILE_OF ("" and
# failure when none: that is `claude`; PROFILE_DAMAGED when the record cannot
# be read). No fork: the list build calls this once per row.
PROFILE_OF=""
profile_of_set() {
    PROFILE_OF=""
    _profile_recorded_set "${TOWER_PROFILE_META_DIR}/$1.profile" || return 1
    PROFILE_OF="$PROFILE_RECORDED"
}

# Record profile $2 ("" or claude = none) for session $1, atomically.
profile_save() {
    local id="$1" name="${2:-}"
    local f="${TOWER_PROFILE_META_DIR}/${id}.profile" tmp
    if [[ -z "$name" || "$name" == "$PROFILE_CLAUDE" ]]; then
        rm -f "$f" 2>/dev/null || true
        return 0
    fi
    profile_name_valid "$name" || return 1
    mkdir -p "${f%/*}" 2>/dev/null || true
    tmp="${f}.$$"
    if printf '%s\n' "$name" >"$tmp" 2>/dev/null && mv -f "$tmp" "$f"; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    return 1
}

profile_clear() {
    rm -f "${TOWER_PROFILE_META_DIR}/$1.profile" 2>/dev/null || true
}

# The command to type into the pane: the claude command as-is for claude, or
# the wrapper that sets the profile's variables first.
profile_launch_cmd() {
    local name="$1" cmd="$2" exec_q
    if [[ -z "$name" || "$name" == "$PROFILE_CLAUDE" ]]; then
        printf '%s' "$cmd"
        return 0
    fi
    printf -v exec_q '%q' "$TOWER_PROFILE_EXEC"
    printf '%s %s %s' "$exec_q" "$name" "$cmd"
}

# The model a definition names, for `profile list` ("" when none). The model
# is not a secret; the endpoint/base-url and the model are the only values
# profile list ever prints.
profile_model() {
    local k m=""
    for k in ANTHROPIC_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL; do
        if m=$(profile_field "$k") && [[ -n "$m" ]]; then
            printf '%s\n' "$m"
            return 0
        fi
    done
    return 0
}
