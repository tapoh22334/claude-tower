#!/usr/bin/env bash
# project-list.sh - `tower project list`: the directories a session can be
# started in by name (#235). First the projects on the Navigator list, in
# their order, then the directories right under ~/working (TOWER_PROJECTS_DIR
# overrides), by name, then the projects of Tower's sessions that neither
# covers. Each directory once. Left out: a registered directory that is gone
# and hidden directories. A linked worktree (.git is a file) stands for its
# repository, as in the Navigator: the repository is listed, not the worktree.
# One path per line, or with --json an array of {name, dir, registered,
# sessions}: sessions holds the ids of Tower's sessions whose project is that
# directory, the way the Navigator groups them (a worktree's session belongs
# to its repository, and a session in a subdirectory of a registered parent
# belongs to its own project, not the parent).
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
        [[ -d "$d" ]] || continue
        # A worktree stands for its repository; a symlink for its target.
        if [[ -f "$d/.git" || -L "$d" ]]; then
            d=$(project_root_dir "$d")
            [[ -d "$d" ]] || continue
        fi
        _add "$d" 0
    done < <(find "$PARENT" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) ! -name '.*' 2>/dev/null | LC_ALL=C sort)
fi

# Session ids per project dir, as the Navigator groups them.
declare -A _ids=()
while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    root=$(session_project_dir "$id")
    [[ -n "$root" ]] || continue
    _ids[$root]+="${_ids[$root]:+ }$id"
done < <(list_metadata)

# A session's project that is neither registered nor under ~/working (the
# Navigator builds projects.list from its sessions only once it runs).
while IFS= read -r d; do
    [[ -d "$d" ]] && _add "$d" 0
done < <(printf '%s\n' "${!_ids[@]}" | LC_ALL=C sort)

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
    ids=""
    for id in ${_ids[$d]-}; do
        ids+="${ids:+,}$(_json_str "$id")"
    done
    printf '{"name":%s,"dir":%s,"registered":%s,"sessions":[%s]}' "$(_json_str "${d##*/}")" "$(_json_str "$d")" \
        "$( ((REGISTERED[i])) && echo true || echo false)" "$ids"
done
printf ']\n'
