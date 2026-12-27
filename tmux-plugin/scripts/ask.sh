#!/usr/bin/env bash
# ask.sh - `tower ask`: put one question to a throwaway Claude (#208).
#
#   tower ask start <dir> [--timeout S] [--question-file PATH|-]
#                        [--profile <name>] [QUESTION...]
#       Start a run in <dir> and print its id at once. The question comes
#       from the arguments, or from a file (- = stdin). S is the time limit,
#       1 to 900 seconds (default 300). The run uses <name>'s profile, or
#       the whole-Tower default when --profile is not given (never a group's).
#   tower ask show <id> [--wait S] [--json]
#       Print a run: its state (running, ok, timeout, failed), then the
#       answer, the tool calls that were refused and the Claude session id. --wait waits up to S
#       seconds for a running one to end.
#   tower ask list [--json]
#       Every kept run, newest first: id, state, dir, the question's first
#       line (tab-separated).
#
# The Claude it starts may read and edit files but is asked nothing: other
# calls needing approval are refused (see ask-exec.sh). Tower keeps no
# session of it, only the question and the answer under ~/.claude-tower/ask;
# Claude keeps its transcript (the session id is in the record). Exit 2 for a
# usage error, 1 for an unknown run.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/ask.sh
source "$SCRIPT_DIR/../lib/ask.sh"
# shellcheck source=../lib/profiles.sh
source "$SCRIPT_DIR/../lib/profiles.sh"

usage() {
    cat >&2 <<'EOF'
Usage: tower ask start <dir> [--timeout S] [--question-file PATH|-]
                         [--profile <name>] [QUESTION...]
       tower ask show <id> [--wait S] [--json]
       tower ask list [--json]
EOF
}

die_usage() {
    printf 'tower ask: %s\n' "$1" >&2
    usage
    exit 2
}

_need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    echo "tower ask: --json needs jq" >&2
    exit 1
}

cmd_start() {
    local dir="" limit=$ASK_TIMEOUT_DEFAULT qfile="" question="" id base run n=1
    local profile=""
    local -a words=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --timeout)
                [[ "${2:-}" =~ ^[0-9]+$ ]] || die_usage "--timeout needs a number of seconds"
                limit=$((10#$2))
                shift
                ;;
            --profile)
                [[ -n "${2:-}" ]] || die_usage "--profile needs a profile name"
                profile="$2"
                shift
                ;;
            --question-file)
                [[ -n "${2:-}" ]] || die_usage "--question-file needs a path (- for stdin)"
                qfile="$2"
                shift
                ;;
            --)
                shift
                words+=("$@")
                break
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            -*) die_usage "unknown option: $1" ;;
            *)
                if [[ -z "$dir" ]]; then
                    dir="$1"
                else
                    words+=("$1")
                fi
                ;;
        esac
        shift
    done
    [[ -n "$dir" ]] || die_usage "a directory is required"
    [[ -d "$dir" ]] || die_usage "no such directory: $dir"
    dir=$(cd "$dir" && pwd -P)
    ((limit >= 1 && limit <= ASK_TIMEOUT_MAX)) ||
        die_usage "--timeout must be 1 to $ASK_TIMEOUT_MAX seconds"
    if [[ -n "$qfile" ]]; then
        ((${#words[@]} == 0)) || die_usage "give the question as arguments or --question-file, not both"
        if [[ "$qfile" == - ]]; then
            question=$(cat)
        else
            [[ -r "$qfile" ]] || die_usage "cannot read $qfile"
            question=$(<"$qfile")
        fi
    else
        question="${words[*]-}"
    fi
    [[ "$question" =~ [^[:space:]] ]] || die_usage "the question is empty"

    # The profile the run uses (REQ-012-007/008): an explicit name wins,
    # otherwise the whole-Tower default — never a group's.
    if [[ -z "$profile" ]]; then
        profile=$(profile_default)
    fi
    if ! profile_load "$profile"; then
        printf 'tower ask: %s (--profile claude asks Claude)\n' "$PROFILE_ERR" >&2
        exit 1
    fi

    # Two runs started within a second by one process share time and pid:
    # mkdir without -p claims the name, a taken one gets a suffix.
    base="$(date +%Y%m%d-%H%M%S)-$$"
    id="$base"
    mkdir -p "$ASK_DIR" || exit 1
    until mkdir "$ASK_DIR/$id" 2>/dev/null; do
        ((n++ < 100)) || {
            echo "tower ask: cannot create a run under $ASK_DIR" >&2
            exit 1
        }
        id="$base-$n"
    done
    run="$ASK_DIR/$id"
    printf '%s\n' "$question" >"$run/question"
    printf '%s\n' "$dir" >"$run/dir"
    printf '%s\n' "$limit" >"$run/timeout"
    if ! printf '%s\n' "$profile" >"$run/profile"; then
        echo "tower ask: cannot write under $run" >&2
        exit 1
    fi
    date +%s >"$run/started"
    # Its own session (setsid) and no inherited descriptors, so the caller
    # neither waits for it nor stops it by exiting.
    setsid "$SCRIPT_DIR/ask-exec.sh" "$run" </dev/null >/dev/null 2>&1 3>&- &
    disown $! 2>/dev/null || true
    ask_prune
    printf '%s\n' "$id"
}

# Print run $1 as JSON.
_show_json() {
    local run="$ASK_DIR/$1" f
    local question="" dir="" answer="" denied="" started="" finished="" limit="" session=""
    [[ -f "$run/question" ]] && question=$(<"$run/question")
    [[ -f "$run/answer" ]] && answer=$(<"$run/answer")
    [[ -f "$run/denied" ]] && denied=$(<"$run/denied")
    _ask_read "$run/dir" && dir="$ASK_LINE"
    _ask_read "$run/session" && session="$ASK_LINE"
    for f in started finished timeout; do
        _ask_read "$run/$f" || continue
        [[ "$ASK_LINE" =~ ^[0-9]+$ ]] || continue
        case "$f" in
            started) started="$ASK_LINE" ;;
            finished) finished="$ASK_LINE" ;;
            timeout) limit="$ASK_LINE" ;;
        esac
    done
    jq -n --arg id "$1" --arg state "$ASK_STATE" --arg dir "$dir" \
        --arg question "$question" --arg answer "$answer" --arg denied "$denied" \
        --arg started "$started" --arg finished "$finished" --arg limit "$limit" \
        --arg session "$session" --arg now "$(date +%s)" '
        def num: if . == "" then null else tonumber end;
        {id: $id, state: $state, dir: $dir, question: $question,
         answer: (if $state == "running" then null else $answer end),
         denied: ($denied | split("\n") | map(select(length > 0))),
         started: ($started | num), finished: ($finished | num),
         timeout_seconds: ($limit | num),
         session_id: (if $session == "" then null else $session end),
         elapsed_seconds: (if $started == "" then null
                           else (($finished | num) // ($now | num)) - ($started | num) end)}'
}

cmd_show() {
    local id="" wait=0 json=0 end
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --wait)
                [[ "${2:-}" =~ ^[0-9]+$ ]] || die_usage "--wait needs a number of seconds"
                wait=$((10#$2))
                shift
                ;;
            --json) json=1 ;;
            -h | --help)
                usage
                exit 0
                ;;
            -*) die_usage "unknown option: $1" ;;
            *)
                [[ -z "$id" ]] || die_usage "only one run can be given"
                id="$1"
                ;;
        esac
        shift
    done
    [[ -n "$id" ]] || die_usage "a run id is required"
    if ! ask_valid_id "$id" || [[ ! -d "$ASK_DIR/$id" ]]; then
        echo "tower ask: no such run: $id" >&2
        exit 1
    fi
    ((json)) && _need_jq
    end=$((SECONDS + wait))
    ask_state "$id"
    while [[ "$ASK_STATE" == running ]] && ((SECONDS < end)); do
        sleep 1
        ask_state "$id"
    done
    if ((json)); then
        _show_json "$id"
        return
    fi
    printf '%s\n' "$ASK_STATE"
    [[ "$ASK_STATE" == running ]] && return 0
    printf '\n'
    [[ -f "$ASK_DIR/$id/answer" ]] && cat "$ASK_DIR/$id/answer"
    if [[ -s "$ASK_DIR/$id/denied" ]]; then
        printf '\nDenied:\n'
        sed 's/^/- /' "$ASK_DIR/$id/denied"
    fi
    if _ask_read "$ASK_DIR/$id/session"; then
        printf '\nSession: %s\n' "$ASK_LINE"
    fi
    return 0
}

cmd_list() {
    local json=0 id dir question
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json) json=1 ;;
            *) die_usage "unknown argument: $1" ;;
        esac
        shift
    done
    ((json)) && _need_jq
    ask_list_runs
    {
        for id in ${ASK_IDS[@]+"${ASK_IDS[@]}"}; do
            ask_state "$id"
            dir=""
            question=""
            _ask_read "$ASK_DIR/$id/dir" && dir="$ASK_LINE"
            _ask_read "$ASK_DIR/$id/question" && question="$ASK_LINE"
            question="${question//$'\t'/ }"
            printf '%s\t%s\t%s\t%s\n' "$id" "$ASK_STATE" "$dir" "$question"
        done
    } | if ((json)); then
        jq -R -s 'split("\n") | map(select(length > 0) | split("\t") |
            {id: .[0], state: .[1], dir: .[2], question: .[3]})'
    else
        cat
    fi
}

case "${1:-}" in
    start)
        shift
        cmd_start "$@"
        ;;
    show)
        shift
        cmd_show "$@"
        ;;
    list)
        shift
        cmd_list "$@"
        ;;
    -h | --help | help)
        usage
        exit 0
        ;;
    *)
        die_usage "unknown subcommand: ${1:-<none>} (expected start, show or list)"
        ;;
esac
