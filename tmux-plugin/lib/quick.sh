#!/usr/bin/env bash
# shellcheck shell=bash
# quick.sh - The record of `:` quick runs (value/006-nav-quick-command).
#
# A `:` instruction runs as a one-shot, non-interactive Claude in the
# background (scripts/quick-exec.sh). Each run is a directory under
# QUICK_DIR, named so that a plain glob lists them oldest first:
#
#   <YYYYmmdd-HHMMSS>-<pid>/
#     prompt     the instruction, as typed
#     row        "id<TAB>label<TAB>dir" of the cursor row when it was sent
#     started    epoch seconds
#     pid        the worker's pid (written by quick-exec.sh)
#     finished   epoch seconds        ┐
#     exit       claude's exit code   │ written when the run ends
#     output     what to show a human │
#     status     ok | failed          ┘ (status last: it marks the run done)
#     seen       present once a failure has been noticed (the `:` prompt
#                was opened after it)
#
# The record lives in ~/.claude-tower, not /tmp: it is what the person reads
# when a run failed, and /tmp is gone after a reboot.
#
# Sourced by navigator-list.sh (through nav-quick.sh), navigator-view.sh and
# quick-exec.sh. Needs nothing from common.sh beyond plain bash.

QUICK_DIR="${CLAUDE_TOWER_QUICK_DIR:-$HOME/.claude-tower/quick}"
QUICK_KEEP="${CLAUDE_TOWER_QUICK_KEEP:-100}"

# Time without a fork where bash can (printf %(...)T is bash 4.2+; the
# project supports 4.0). _quick_now sets QUICK_NOW to epoch seconds;
# _quick_strftime FORMAT EPOCH sets QUICK_TIME.
if printf -v QUICK_NOW '%(%s)T' -1 2>/dev/null && [[ "$QUICK_NOW" =~ ^[0-9]+$ ]]; then
    _quick_now() { printf -v QUICK_NOW '%(%s)T' -1; }
    _quick_strftime() { printf -v QUICK_TIME "%($1)T" "$2"; }
else
    _quick_now() { QUICK_NOW=$(date +%s); }
    _quick_strftime() {
        QUICK_TIME=$(date -d "@$2" "+$1" 2>/dev/null || date -r "$2" "+$1" 2>/dev/null)
    }
fi
QUICK_TIME=""

# Run ids, newest first, into QUICK_IDS. A glob, not ls: no fork, and the
# names sort by time.
QUICK_IDS=()
quick_list_runs() {
    local d i
    local -a all=()
    QUICK_IDS=()
    [[ -d "$QUICK_DIR" ]] || return 0
    # No trailing slash in the pattern: it would compare "id/" with
    # "id-2/", and "-" sorts before "/", putting a same-second suffix first.
    for d in "$QUICK_DIR"/*; do
        [[ -d "$d" ]] || continue
        all+=("${d##*/}")
    done
    for ((i = ${#all[@]} - 1; i >= 0; i--)); do
        QUICK_IDS+=("${all[$i]}")
    done
}

# First line of file $1, into QUICK_LINE ("" when missing). `read`, not cat,
# so the Navigator's refresh tick does not fork per run.
QUICK_LINE=""
_quick_read() {
    QUICK_LINE=""
    [[ -f "$1" ]] || return 1
    IFS= read -r QUICK_LINE <"$1" || [[ -n "$QUICK_LINE" ]]
}

# Whole file $1, into QUICK_TEXT. The prompt is one line as typed, but read
# it whole so nothing a run wrote is ever cut.
QUICK_TEXT=""
_quick_slurp() {
    QUICK_TEXT=""
    [[ -f "$1" ]] || return 1
    QUICK_TEXT=$(<"$1")
}

# State of run $1 into QUICK_STATE: running | ok | failed.
# A run with no status whose worker is gone died without writing a result
# (killed, machine rebooted): that is a failure, never "running" forever.
QUICK_STATE=""
quick_state() {
    local dir="$QUICK_DIR/$1"
    QUICK_STATE=failed
    if _quick_read "$dir/status"; then
        [[ "$QUICK_LINE" == ok ]] && QUICK_STATE=ok
        return 0
    fi
    if _quick_read "$dir/pid" && [[ "$QUICK_LINE" =~ ^[0-9]+$ ]] &&
        kill -0 "$QUICK_LINE" 2>/dev/null; then
        QUICK_STATE=running
        return 0
    fi
    # Just created: the worker has not written its pid yet.
    _quick_now
    if [[ ! -f "$dir/pid" ]] && _quick_read "$dir/started" &&
        [[ "$QUICK_LINE" =~ ^[0-9]+$ ]] && ((QUICK_NOW - QUICK_LINE < 10)); then
        QUICK_STATE=running
    fi
    return 0
}

# Newest failed run nobody has noticed yet, into QUICK_UNSEEN ("" for none).
# Looks at the newest 20 only: the refresh tick runs this every two seconds.
QUICK_UNSEEN=""
quick_find_unseen_failure() {
    local id n=0
    QUICK_UNSEEN=""
    quick_list_runs
    # ${a[@]+...}: an empty array is "unbound" under set -u before bash 4.4.
    for id in ${QUICK_IDS[@]+"${QUICK_IDS[@]}"}; do
        ((n++ >= 20)) && break
        [[ -f "$QUICK_DIR/$id/seen" ]] && continue
        quick_state "$id"
        if [[ "$QUICK_STATE" == failed ]]; then
            QUICK_UNSEEN="$id"
            return 0
        fi
    done
    return 0
}

# Opening the `:` prompt is noticing: the history is right there.
quick_mark_seen() {
    local id
    quick_list_runs
    for id in ${QUICK_IDS[@]+"${QUICK_IDS[@]}"}; do
        [[ -f "$QUICK_DIR/$id/seen" ]] && continue
        quick_state "$id"
        [[ "$QUICK_STATE" == failed ]] && : >"$QUICK_DIR/$id/seen" 2>/dev/null
    done
    return 0
}

# Keep the newest QUICK_KEEP runs. A run still going is never removed.
quick_prune() {
    local i id
    quick_list_runs
    for ((i = QUICK_KEEP; i < ${#QUICK_IDS[@]}; i++)); do
        id="${QUICK_IDS[$i]}"
        [[ -n "$id" && -d "$QUICK_DIR/$id" ]] || continue
        quick_state "$id"
        [[ "$QUICK_STATE" == running ]] && continue
        rm -rf -- "${QUICK_DIR:?}/$id"
    done
}

# Start a run: $1 instruction, $2 row id, $3 row label, $4 row dir.
# Echoes the run id. Returns at once — the worker runs in its own session
# (setsid), so neither the list loop nor quitting the Navigator waits for or
# stops it.
quick_start() {
    local text="$1" row_id="$2" row_label="$3" row_dir="$4"
    local base id dir exec_sh n=1
    exec_sh="${QUICK_EXEC:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/quick-exec.sh}"
    _quick_now
    _quick_strftime '%Y%m%d-%H%M%S' "$QUICK_NOW"
    # The list loop is one process, so two runs sent within a second share
    # time and pid. mkdir without -p claims the name; a taken one gets a
    # suffix, which still sorts after it.
    base="$QUICK_TIME-$$"
    id="$base"
    mkdir -p "$QUICK_DIR" || return 1
    until mkdir "$QUICK_DIR/$id" 2>/dev/null; do
        ((n++ < 100)) || return 1
        id="$base-$n"
    done
    dir="$QUICK_DIR/$id"
    printf '%s\n' "$text" >"$dir/prompt"
    printf '%s\t%s\t%s\n' "$row_id" "$row_label" "$row_dir" >"$dir/row"
    printf '%s\n' "$QUICK_NOW" >"$dir/started"
    # Every inherited descriptor closed or pointed away (3 included: a test
    # harness waits on it), so nothing the Navigator holds keeps it alive.
    setsid "$exec_sh" "$dir" </dev/null >/dev/null 2>&1 3>&- &
    disown $! 2>/dev/null || true
    quick_prune
    printf '%s\n' "$id"
}

# ----------------------------------------------------------------------------
# Which run the view pane shows
#
# While the `:` prompt walks the history, the right-hand pane shows the run
# under the history cursor instead of the cursor row's session. The file
# holds "<list pid> <run id>". It is only honoured while that list process is
# alive, so a Navigator that died mid-history never leaves the next one's
# view pane stuck on an old run.
# ----------------------------------------------------------------------------

QUICK_VIEW_FILE="${TOWER_NAV_STATE_DIR:-${CLAUDE_TOWER_NAV_STATE_DIR:-/tmp/claude-tower}}/quick_view"

# The run the view pane should show, into QUICK_VIEW_RUN ("" = none).
QUICK_VIEW_RUN=""
quick_view_run() {
    local pid run
    QUICK_VIEW_RUN=""
    _quick_read "$QUICK_VIEW_FILE" || return 1
    read -r pid run <<<"$QUICK_LINE"
    [[ "$pid" =~ ^[0-9]+$ && -n "$run" ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    [[ -d "$QUICK_DIR/$run" ]] || return 1
    QUICK_VIEW_RUN="$run"
}

# The list loop's pid. $$ is the script's own pid, which is the list loop:
# quick_view_set is never called from a subshell.
quick_view_set() {
    mkdir -p "${QUICK_VIEW_FILE%/*}" 2>/dev/null || true
    printf '%s %s\n' "$$" "$1" >"$QUICK_VIEW_FILE"
}

# Remove the file whoever wrote it: a new list loop starting up clears what
# a dead one left.
quick_view_clear() {
    rm -f "$QUICK_VIEW_FILE" 2>/dev/null || true
}

# Remove the file only if this list loop wrote it, so closing the prompt in a
# second Navigator never takes the view away from the one showing a run.
quick_view_clear_mine() {
    local pid run
    _quick_read "$QUICK_VIEW_FILE" || return 0
    read -r pid run <<<"$QUICK_LINE"
    [[ "$pid" == "$$" ]] && quick_view_clear
    return 0
}
