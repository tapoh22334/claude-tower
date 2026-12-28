#!/usr/bin/env bash
# profile.sh - tower profile: list, default and switch (value/012-provider-profiles).
#
#   tower profile list [--json]
#       Every profile, claude included: name, the default mark, its endpoint
#       and model, and why it cannot be used. Key values are never printed.
#   tower profile default [<name>]
#       Without a name, print the whole-Tower default. With one, set it.
#   tower profile switch <name> --session <id> [--force]
#       Move a running session to <name>, keeping its conversation; a dormant
#       session only records the change.
#
# Exit 2 for a usage error, 1 for a refusal or an unusable profile. Nothing
# is changed on a refusal.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="profile.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    cat >&2 <<'EOF'
Usage: tower profile list [--json]
       tower profile default [<name>]
       tower profile switch <name> --session <id> [--force]
EOF
}

_usage_error() {
    handle_error "$1"
    usage
    exit 2
}

# --- list --------------------------------------------------------------------

_cmd_list() {
    local json=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json) json=1 ;;
            *) _usage_error "unknown argument: $1" ;;
        esac
        shift
    done

    local default
    default=$(profile_default)

    # claude first, then the .env files by name.
    profile_names_set
    local -a names=("${PROFILE_NAMES[@]}")

    local i name endpoint model reason mark
    if ((json)); then
        echo "["
    fi
    local sep=""
    for ((i = 0; i < ${#names[@]}; i++)); do
        name="${names[$i]}"
        endpoint=""
        model=""
        reason=""
        if ! profile_load "$name"; then
            reason="$PROFILE_ERR"
        else
            endpoint=$(profile_endpoint)
            model=$(profile_model)
        fi
        mark=""
        [[ "$name" == "$default" ]] && mark="*"
        if ((json)); then
            local name_j endpoint_j model_j reason_j
            _json_str_set "$name" && name_j="$JSON_STR"
            _json_str_set "$endpoint" && endpoint_j="$JSON_STR"
            _json_str_set "$model" && model_j="$JSON_STR"
            _json_str_set "$reason" && reason_j="$JSON_STR"
            printf '%s{"name":%s,"default":%s,"endpoint":%s,"model":%s,"usable":%s,"reason":%s}' \
                "$sep" "$name_j" "$([[ "$name" == "$default" ]] && echo true || echo false)" \
                "$endpoint_j" "$model_j" "$([[ -z "$reason" ]] && echo true || echo false)" "$reason_j"
            sep=","
        else
            printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$mark" "$endpoint" "$model" "$reason"
        fi
    done
    if ((json)); then
        echo
        echo "]"
    fi
}

# --- default -----------------------------------------------------------------

_cmd_default() {
    local name="${1:-}"
    if [[ -z "$name" ]]; then
        profile_default
        return 0
    fi
    if [[ "${2:-}" != "" ]]; then
        _usage_error "only one profile name can be given"
    fi
    if ! profile_default_write "$name"; then
        handle_error "$PROFILE_ERR"
        exit 1
    fi
    printf '%s\n' "$name"
}

# --- switch ------------------------------------------------------------------

# The one line under the refusal, as the Navigator shows it.
_switch_refuse() {
    handle_error "$1"
    exit 1
}

_cmd_switch() {
    local name="${1:-}" session="" force=0
    shift
    [[ -n "$name" ]] || _usage_error "a profile name is required"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --session)
                [[ -n "${2:-}" ]] || _usage_error "--session needs a session id"
                session="$2"
                shift
                ;;
            --force) force=1 ;;
            *) _usage_error "unknown argument: $1" ;;
        esac
        shift
    done
    [[ -n "$session" ]] || _usage_error "--session <id> is required"

    if ! profile_load "$name"; then
        handle_error "$PROFILE_ERR"
        exit 1
    fi
    local id
    if ! id=$(ensure_tower_prefix "$session" 2>/dev/null) || ! has_metadata "$id"; then
        _switch_refuse "Not a Tower session: ${session#tower_}"
    fi

    # The session that runs this command cannot be switched under itself.
    local self=""
    self=$(current_tower_session) || self=""
    if [[ -n "$self" && "$self" == "$id" ]]; then
        _switch_refuse "This is the session the command runs in — switch it from somewhere else"
    fi

    local state
    state=$(get_display_state "$id")
    case "$state" in
        external)
            _switch_refuse "Running outside Tower (◇) — switch it from its own terminal"
            ;;
        dead)
            _switch_refuse "Its directory is gone (✗) — it cannot be started"
            ;;
        lost)
            _switch_refuse "Its transcript is gone (?) — it cannot be started"
            ;;
        '')
            _switch_refuse "Session not registered: ${session#tower_}"
            ;;
    esac

    # The conversation the row stands for: the live one, or the last seen live.
    build_live_id_map
    local resume_id jsonl
    resume_id=$(live_claude_id "$id")
    jsonl=$(find_session_jsonl "$resume_id") || jsonl=""
    # --force does not help here: claude itself would refuse the resume.
    if [[ -n "$jsonl" ]] && ! profile_can_resume "$jsonl"; then
        _switch_refuse "It runs in Claude's Code Mode, which cannot move to $name"
    fi

    local old_profile="$PROFILE_CLAUDE"
    profile_of_set "$id" && old_profile="$PROFILE_OF"

    # A dormant session only records the change (REQ-012-016).
    if [[ "$state" == dormant ]]; then
        profile_save "$id" "$name" || _switch_refuse "Could not save the session's profile"
        profile_move_mark "$id" "$old_profile" "$name"
        printf 'Will start with %s\n' "$name"
        return 0
    fi

    # Two captures: the attention patterns are written for plain text, and
    # telling typed text from the grey suggestion needs the colours.
    local text="" coloured="" cwd=""
    text=$(session_tmux capture-pane -p -t "=${id}:^" 2>/dev/null) || text=""
    coloured=$(session_tmux capture-pane -e -p -t "=${id}:^" 2>/dev/null) || coloured=""
    cwd=$(session_tmux display-message -p -t "${id}:^" '#{pane_current_path}' 2>/dev/null) || cwd=""

    if [[ -n "$cwd" ]] && ! profile_settings_ok "$cwd"; then
        _switch_refuse "$PROFILE_ERR"
    fi

    if ((!force)); then
        session_attention "$id" "$state" "$text"
        case "$ATTENTION" in
            needs_approval)
                _switch_refuse "It is asking you something — answer it first"
                ;;
            working | background)
                _switch_refuse "Still working — wait, or: tower profile switch $name --session $id --force"
                ;;
        esac
        if pane_input_set "$coloured" && [[ -n "${PANE_INPUT//[[:space:]]/}" ]]; then
            _switch_refuse "Unsent text in its input — send or clear it first"
        fi
    fi

    # The claude pid to wait for.
    local old_pid=""
    old_pid=$(conversation_running_pid "$resume_id")
    # r and restore type the launch command from the background, seconds after
    # the tmux session appears. Switching in that gap would type a second one.
    if [[ -z "$old_pid" ]]; then
        local created now
        created=$(session_tmux display-message -p -t "${id}:^" '#{session_created}' 2>/dev/null) || created=0
        printf -v now '%(%s)T' -1
        if ((now - ${created:-0} < 15)); then
            _switch_refuse "It is still starting — try again in a few seconds"
        fi
    fi

    local program
    if ! program=$(_resolve_tower_program); then
        handle_error "Cannot find ${TOWER_PROGRAM%% *} on PATH or in ~/.local/bin (set CLAUDE_TOWER_PROGRAM to its full path)"
        exit 1
    fi
    session_hooks_flag_set
    local claude_cmd
    if [[ -n "$jsonl" ]]; then
        claude_cmd="$program$HOOKS_FLAG --resume $resume_id"
    else
        # No conversation yet: start the same id afresh. After a /clear that
        # is the live id; the row's own id already has a transcript.
        claude_cmd="$program$HOOKS_FLAG --session-id $resume_id"
    fi
    local pane_cmd
    pane_cmd=$(profile_launch_cmd "$name" "$claude_cmd")

    # From here on a failure puts the old record back, so the row never names
    # a profile the session does not run with.
    if ! profile_save "$id" "$name"; then
        _switch_refuse "Could not save the session's profile"
    fi

    if ! session_tmux respawn-pane -k -t "${id}:^" 2>/dev/null; then
        profile_save "$id" "$old_profile" || true
        _switch_refuse "Could not restart the session's pane"
    fi
    hook_state_clear "$id"
    # Wait for the old claude to be gone: resuming before it dies would let
    # two processes write one transcript (#176).
    if [[ -n "$old_pid" ]]; then
        local i
        for ((i = 0; i < 100; i++)); do
            kill -0 "$old_pid" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$old_pid" 2>/dev/null; then
            profile_save "$id" "$old_profile" || true
            _switch_refuse "The conversation is still running as pid $old_pid — end it, then switch again"
        fi
    fi
    if ! _type_claude_command "$id" "$pane_cmd" "${id}:^"; then
        profile_save "$id" "$old_profile" || true
        _switch_refuse "The session's pane restarted, but claude could not be started"
    fi
    # The watcher answers Claude's question about the other account.
    profile_move_mark "$id" "$old_profile" "$name"
    (exec "$TOWER_TRUST_WATCH" "$id" "$cwd") </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true

    printf 'Moved to %s — same conversation\n' "$name"
}

# --- dispatch ----------------------------------------------------------------

case "${1:-}" in
    list)
        shift
        _cmd_list "$@"
        ;;
    default)
        shift
        _cmd_default "$@"
        ;;
    switch)
        shift
        _cmd_switch "$@"
        ;;
    -h | --help | help)
        usage
        exit 0
        ;;
    *)
        _usage_error "unknown profile subcommand: ${1:-<none>} (expected list, default or switch)"
        ;;
esac
