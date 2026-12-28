#!/usr/bin/env bash
# profile-exec.sh - Run a claude command with a profile's variables set.
#
# Usage: profile-exec.sh <name> <command...>
#
# This is the ONLY place that reads a profile's values. It runs in the pane
# as the command typed there; it sets the variables, exports the profile name
# and the list of names it set, and execs the command. The values never pass
# through tmux, send-keys or the pane's shell command line.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/profiles.sh
source "$SCRIPT_DIR/../lib/profiles.sh"

name="${1:-}"
[[ -n "$name" ]] || { echo "profile-exec.sh: no profile name" >&2; exit 1; }
shift
if [[ $# -eq 0 ]]; then
    echo "profile-exec.sh: no command to run" >&2
    exit 1
fi

# A previous profile's variables describe another session; drop them first so
# a variable this profile does not set cannot leak through.
if [[ -n "${CLAUDE_TOWER_PROFILE_VARS:-}" ]]; then
    # shellcheck disable=SC2086  # the list is names this script itself made
    unset $CLAUDE_TOWER_PROFILE_VARS 2>/dev/null || true
fi
unset CLAUDE_TOWER_PROFILE CLAUDE_TOWER_PROFILE_VARS

if ! profile_load "$name"; then
    echo "tower profile: ${PROFILE_ERR}" >&2
    exit 1
fi

if ! profile_settings_ok "$PWD"; then
    echo "tower profile: ${PROFILE_ERR}" >&2
    exit 1
fi

if [[ "$name" != "$PROFILE_CLAUDE" ]]; then
    base=0
    for i in "${!PROFILE_VARS_NAMES[@]}"; do
        [[ "${PROFILE_VARS_NAMES[$i]}" == ANTHROPIC_BASE_URL ]] && base=1
    done
    if ((base)); then
        # Claude's own credentials must not reach the profile's endpoint.
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_CUSTOM_HEADERS CLAUDE_CODE_OAUTH_TOKEN
    fi
    vars=""
    for i in "${!PROFILE_VARS_NAMES[@]}"; do
        key="${PROFILE_VARS_NAMES[$i]}"
        export "$key=${PROFILE_VARS_VALUES[$i]}"
        vars+="${vars:+ }$key"
    done
    export CLAUDE_TOWER_PROFILE="$name"
    export CLAUDE_TOWER_PROFILE_VARS="$vars"
fi

exec "$@"
