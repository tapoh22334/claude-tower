#!/usr/bin/env bash
# shellcheck shell=bash
# ask.sh - The record of `tower ask` runs (value/008-instant-ask, #208).
#
# `tower ask` puts one question (or one small request) to a throwaway
# Claude in a project directory. Tower keeps no session, pane or Navigator
# row of it, only this record of the question and the answer; Claude keeps
# its transcript as for any session. Each run is a directory under ASK_DIR,
# named so that a plain glob lists them oldest first:
#
#   <YYYYmmdd-HHMMSS>-<pid>[-n]/
#     question   the question, as given
#     dir        the directory Claude runs in
#     timeout    the time limit in seconds
#     started    epoch seconds
#     pid        the worker's pid (written by ask-exec.sh)
#     finished   epoch seconds                 ┐
#     exit       claude's exit code            │ written when
#     answer     the answer, or the reason why │ the run ends
#     denied     tool calls refused, one a line│ (status last:
#     session    the Claude session id         │ it marks the end)
#     status     ok | timeout | failed         ┘
#
# Separate from the `:` record (quick-cmd.sh) on purpose: an AI asking many
# questions would otherwise push the person's `:` history out, and a failed
# question would put the `:✗` mark in the Navigator header for something the
# person never typed.
#
# Sourced by scripts/ask.sh and scripts/ask-exec.sh. Plain bash, nothing from
# common.sh.

ASK_DIR="${CLAUDE_TOWER_ASK_DIR:-$HOME/.claude-tower/ask}"
ASK_KEEP="${CLAUDE_TOWER_ASK_KEEP:-100}"
ASK_TIMEOUT_DEFAULT=300
ASK_TIMEOUT_MAX=900

# Run ids, newest first, into ASK_IDS. A glob, not ls: the names sort by time.
# Only names shaped like a run id: anything else under ASK_DIR is not ours,
# and prune would otherwise remove it as a failed run.
# No trailing slash in the pattern: "id/" against "id-2/" would put a
# same-second suffix first ("-" sorts before "/").
ASK_IDS=()
ask_list_runs() {
    local d i
    local -a all=()
    ASK_IDS=()
    [[ -d "$ASK_DIR" ]] || return 0
    for d in "$ASK_DIR"/*; do
        [[ -d "$d" ]] || continue
        ask_valid_id "${d##*/}" || continue
        all+=("${d##*/}")
    done
    for ((i = ${#all[@]} - 1; i >= 0; i--)); do
        ASK_IDS+=("${all[$i]}")
    done
}

# First line of file $1 into ASK_LINE ("" when missing).
ASK_LINE=""
_ask_read() {
    ASK_LINE=""
    [[ -f "$1" ]] || return 1
    IFS= read -r ASK_LINE <"$1" || [[ -n "$ASK_LINE" ]]
}

# Whether pid $1 is still an ask worker, not a later process that reused the
# number after the worker died without writing a status (a reboot, a
# SIGKILL). Where /proc is missing the pid is trusted.
_ask_is_worker() {
    local -a argv=()
    [[ -r "/proc/$1/cmdline" ]] || return 0
    mapfile -d '' argv <"/proc/$1/cmdline" 2>/dev/null || return 0
    [[ "${argv[*]}" == *ask-exec* ]]
}

# A run id is a name made here, never a path: refuse anything else before it
# is joined onto ASK_DIR.
ask_valid_id() {
    [[ "$1" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+(-[0-9]+)?$ ]]
}

# State of run $1 into ASK_STATE: running | ok | timeout | failed.
# A run with no status whose worker is gone died without writing a result:
# that is a failure, never "running" forever.
ASK_STATE=""
ask_state() {
    local dir="$ASK_DIR/$1" now
    ASK_STATE=failed
    if _ask_read "$dir/status"; then
        case "$ASK_LINE" in
            ok | timeout) ASK_STATE="$ASK_LINE" ;;
        esac
        return 0
    fi
    if _ask_read "$dir/pid" && [[ "$ASK_LINE" =~ ^[0-9]+$ ]] &&
        kill -0 "$ASK_LINE" 2>/dev/null && _ask_is_worker "$ASK_LINE"; then
        ASK_STATE=running
        return 0
    fi
    # The worker writes status and exits: it may have done both between the
    # first read and the pid check. Read again before calling it a failure.
    if _ask_read "$dir/status"; then
        case "$ASK_LINE" in
            ok | timeout) ASK_STATE="$ASK_LINE" ;;
        esac
        return 0
    fi
    # Just created: the worker has not written its pid yet.
    now=$(date +%s)
    if [[ ! -f "$dir/pid" ]] && _ask_read "$dir/started" &&
        [[ "$ASK_LINE" =~ ^[0-9]+$ ]] && ((now - ASK_LINE < 10)); then
        ASK_STATE=running
    fi
    return 0
}

# Keep the newest ASK_KEEP runs. A run still going is never removed.
ask_prune() {
    local i id
    ask_list_runs
    for ((i = ASK_KEEP; i < ${#ASK_IDS[@]}; i++)); do
        id="${ASK_IDS[$i]}"
        [[ -n "$id" && -d "$ASK_DIR/$id" ]] || continue
        ask_state "$id"
        [[ "$ASK_STATE" == running ]] && continue
        rm -rf -- "${ASK_DIR:?}/$id"
    done
}
