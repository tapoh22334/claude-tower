#!/usr/bin/env bash
# project-list.sh - `tower project list`: the directories a session can be
# started in by name (#235). First the projects on the Navigator list, in
# their order, then the directories right under ~/working (TOWER_PROJECTS_DIR
# overrides), by name. Each directory once. Left out: a registered directory
# that is gone, hidden directories, and linked worktrees (.git is a file):
# a worktree is the same project as its repository, which is listed already.
# One path per line, or with --json an array of {name, dir, registered}.
# Exit 2 for a usage error. Never asks a question.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="project-list.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    echo "Usage: tower project list [--json]" >&2
}

JSON=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h | --help)
            usage
            exit 0
            ;;
        --json) JSON=1 ;;
        *)
            handle_error "Unknown argument: $1"
            usage
            exit 2
            ;;
    esac
    shift
done

PARENT="${TOWER_PROJECTS_DIR:-$HOME/working}"

declare -A _seen=()
DIRS=()
REGISTERED=()

_add() {
    local d="$1" reg="$2"
    [[ -n "${_seen[$d]+set}" ]] && return 0
    _seen[$d]=1
    DIRS+=("$d")
    REGISTERED+=("$reg")
}

while IFS= read -r line; do
    d=$(project_root_dir "$line")
    [[ -d "$d" ]] || continue
    _add "$d" 1
done < <(list_projects)

if [[ -d "$PARENT" ]]; then
    PARENT=$(cd "$PARENT" && pwd -P)
    while IFS= read -r d; do
        [[ -f "$d/.git" ]] && continue
        _add "$d" 0
    done < <(find "$PARENT" -mindepth 1 -maxdepth 1 -type d ! -name '.*' 2>/dev/null | LC_ALL=C sort)
fi

if ((!JSON)); then
    ((${#DIRS[@]})) && printf '%s\n' "${DIRS[@]}"
    exit 0
fi

_json_str() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//[$'\x01'-$'\x1f']/}"
    printf '"%s"' "$s"
}

printf '['
for i in "${!DIRS[@]}"; do
    ((i)) && printf ','
    d="${DIRS[$i]}"
    printf '{"name":%s,"dir":%s,"registered":%s}' "$(_json_str "${d##*/}")" "$(_json_str "$d")" \
        "$( ((REGISTERED[i])) && echo true || echo false)"
done
printf ']\n'
