#!/usr/bin/env bash
# session-open.sh - `tower open`: start a new session in a project directory
# in the background, optionally with an initial prompt
# (value/001-tower-session-cli, UC2).
#
#   tower open <dir> [--prompt <text> | --prompt-file <path|->] [--wait]
#              [--group <group> [--conductor] | --no-group]
#
# --wait (with a prompt): after the id, print a second line once it is known
# whether Claude took the prompt (#194): "delivered", "needs_approval" (a
# start-up dialog such as the folder-trust question is waiting for a person)
# or "timeout".
#
# --group puts the new session in that group (#239), as its conductor with
# --conductor. Without it, a session opened from a conductor joins the
# conductor's group; --no-group keeps it out.
#
# The prompt is written to a file the program reads at start, so a summary
# with quotes or newlines is never shell-quoted. The session this is run
# from is left alone. On success the new session id is the only thing on
# stdout. Exit 2 for a usage error, 1 when the directory or prompt file is
# missing. Never asks a question.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="session-open.sh"
source "$SCRIPT_DIR/../lib/common.sh"
source "$SCRIPT_DIR/../lib/session-open.sh"
set +e

usage() {
    cat >&2 <<'EOF'
Usage: tower open <dir> [--prompt <text> | --prompt-file <path|->] [--wait]
                        [--profile <name>]
                        [--group <group> [--conductor] | --no-group]
EOF
}

DIR=""
PROMPT=""
PROMPT_FILE=""
WAIT=0
GROUP="" NO_GROUP=0 CONDUCTOR=0
TOWER_PROFILE_WANT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile)
            if [[ -z "${2:-}" ]]; then
                handle_error "--profile needs a profile name"
                exit 2
            fi
            TOWER_PROFILE_WANT="$2"
            shift
            ;;
        --prompt)
            if [[ -z "${2:-}" ]]; then
                handle_error "--prompt needs text"
                exit 2
            fi
            PROMPT="$2"
            shift
            ;;
        --prompt-file)
            if [[ -z "${2:-}" ]]; then
                handle_error "--prompt-file needs a path (or - for stdin)"
                exit 2
            fi
            PROMPT_FILE="$2"
            shift
            ;;
        --group)
            if [[ -z "${2:-}" ]]; then
                handle_error "--group needs a group name or id"
                exit 2
            fi
            GROUP="$2"
            shift
            ;;
        --no-group) NO_GROUP=1 ;;
        --conductor) CONDUCTOR=1 ;;
        --wait)
            WAIT=1
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        -*)
            handle_error "Unknown option: $1"
            usage
            exit 2
            ;;
        *)
            if [[ -n "$DIR" ]]; then
                handle_error "Only one directory can be given (got '$DIR' and '$1')"
                exit 2
            fi
            DIR="$1"
            ;;
    esac
    shift
done

if [[ -z "$DIR" ]]; then
    handle_error "A directory is required"
    usage
    exit 2
fi
if [[ -n "$PROMPT" && -n "$PROMPT_FILE" ]]; then
    handle_error "--prompt and --prompt-file cannot be combined"
    exit 2
fi
if [[ -n "$GROUP" ]] && ((NO_GROUP)); then
    handle_error "--group and --no-group cannot be combined"
    exit 2
fi
if ((CONDUCTOR)) && [[ -z "$GROUP" ]]; then
    handle_error "--conductor needs --group"
    exit 2
fi

# Check the directory before reading the prompt, so a typo in the path does
# not consume stdin first.
if [[ ! -d "${DIR/#\~/$HOME}" ]]; then
    handle_error "Directory not found: $DIR"
    exit 1
fi

group_choose_new "$GROUP" "$NO_GROUP" "$CONDUCTOR" || exit 1
PROMPT_TMP=$(prompt_to_file "$PROMPT" "$PROMPT_FILE") || exit 1
ID=$(open_session_in_dir "$DIR" "$PROMPT_TMP") || exit 1
echo "$ID"
if ((WAIT)) && [[ -n "$PROMPT_TMP" ]]; then
    await_first_prompt "$ID" "$(cd -P -- "${DIR/#\~/$HOME}" && pwd -P)"
fi
