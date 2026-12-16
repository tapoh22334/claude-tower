#!/usr/bin/env bash
# project-add.sh - `tower project add`: put a directory on the Navigator's
# project list without starting a session there. The counterpart of
# project-rm.sh, with the same arguments and output: the canonical path on
# stdout. Already registered is not an error. Exit 2 for a usage error, 1 when
# the directory does not exist. Never asks a question.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="project-add.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e

usage() {
    echo "Usage: tower project add <dir>" >&2
}

DIR=""
while [[ $# -gt 0 ]]; do
    case "$1" in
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

CANON=$(canon_project_dir "$DIR") || {
    handle_error "Not an absolute path: $DIR"
    exit 2
}
if [[ ! -d "$CANON" ]]; then
    handle_error "No such directory: $CANON"
    exit 1
fi
# A worktree path names the project it is listed under: its repository (#154).
CANON=$(project_root_dir "$CANON")
if project_registered "$CANON"; then
    handle_info "Already on the Navigator list: $CANON" >&2
    echo "$CANON"
    exit 0
fi
register_project "$CANON" || {
    handle_error "Could not update the project list"
    exit 1
}
handle_success "Added to the Navigator list: $CANON" >&2
echo "$CANON"
