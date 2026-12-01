#!/usr/bin/env bash
# shellcheck shell=bash
# quick-cmd.sh - The record of `:` quick runs (value/006-nav-quick-command).
#
# A `:` instruction runs as a one-shot, non-interactive Claude in the
# background (scripts/quick-cmd-exec.sh). Each run is a directory under
# QUICK_CMD_DIR, named so that a plain glob lists them oldest first:
#
#   <YYYYmmdd-HHMMSS>-<pid>/
#     prompt     the instruction, as typed
#     row        "id<TAB>label<TAB>dir" of the cursor row when it was sent
#     started    epoch seconds
#     pid        the worker's pid (written by quick-cmd-exec.sh)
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
# Sourced by navigator-list.sh (through nav-quick-cmd.sh), navigator-view.sh and
# quick-cmd-exec.sh. Needs nothing from common.sh beyond plain bash.

QUICK_CMD_DIR="${CLAUDE_TOWER_QUICK_CMD_DIR:-$HOME/.claude-tower/quick-cmd}"

# The record used to live in ~/.claude-tower/quick (before #147). Move it
# once, so the history survives the rename. Only for the default place: a
# directory named by the environment is the caller's own. Not while an old
# worker is still writing there: it writes by absolute path, and moving the
# directory under it would lose that run's result. mv is atomic, so two
# processes sourcing this at once cannot both move it.
_quick_cmd_migrate() {
    local old="$HOME/.claude-tower/quick" pid
    [[ -z "${CLAUDE_TOWER_QUICK_CMD_DIR:-}" && -d "$old" && ! -e "$QUICK_CMD_DIR" ]] || return 0
    local d now started
    printf -v now '%(%s)T' -1
    for d in "$old"/*/; do
        d="${d%/}"
        [[ -f "$d/status" ]] && continue
        # A worker starting right now (started by an old Navigator through
        # the quick-exec.sh shim) has not written its pid yet, and may be
        # this very process: count a run started in the last 10 s as live.
        if [[ ! -f "$d/pid" ]]; then
            read -r started <"$d/started" 2>/dev/null || continue
            [[ "$started" =~ ^[0-9]+$ ]] && ((now - started < 10)) && return 0
            continue
        fi
        read -r pid <"$d/pid" 2>/dev/null || continue
        [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && return 0
    done
    mv "$old" "$QUICK_CMD_DIR" 2>/dev/null || true
}
_quick_cmd_migrate
QUICK_CMD_KEEP="${CLAUDE_TOWER_QUICK_CMD_KEEP:-100}"

# Time without a fork where bash can (printf %(...)T is bash 4.2+; the
# project supports 4.0). _quick_cmd_now sets QUICK_CMD_NOW to epoch seconds;
# _quick_cmd_strftime FORMAT EPOCH sets QUICK_CMD_TIME.
if printf -v QUICK_CMD_NOW '%(%s)T' -1 2>/dev/null && [[ "$QUICK_CMD_NOW" =~ ^[0-9]+$ ]]; then
    _quick_cmd_now() { printf -v QUICK_CMD_NOW '%(%s)T' -1; }
    _quick_cmd_strftime() { printf -v QUICK_CMD_TIME "%($1)T" "$2"; }
else
    _quick_cmd_now() { QUICK_CMD_NOW=$(date +%s); }
    _quick_cmd_strftime() {
        QUICK_CMD_TIME=$(date -d "@$2" "+$1" 2>/dev/null || date -r "$2" "+$1" 2>/dev/null)
    }
fi
QUICK_CMD_TIME=""

# Run ids, newest first, into QUICK_CMD_IDS. A glob, not ls: no fork, and the
# names sort by time.
QUICK_CMD_IDS=()
quick_cmd_list_runs() {
    local d i
    local -a all=()
    QUICK_CMD_IDS=()
    [[ -d "$QUICK_CMD_DIR" ]] || return 0
    # No trailing slash in the pattern: it would compare "id/" with
    # "id-2/", and "-" sorts before "/", putting a same-second suffix first.
    for d in "$QUICK_CMD_DIR"/*; do
        [[ -d "$d" ]] || continue
        all+=("${d##*/}")
    done
    for ((i = ${#all[@]} - 1; i >= 0; i--)); do
        QUICK_CMD_IDS+=("${all[$i]}")
    done
}

# First line of file $1, into QUICK_CMD_LINE ("" when missing). `read`, not cat,
# so the Navigator's refresh tick does not fork per run.
QUICK_CMD_LINE=""
_quick_cmd_read() {
    QUICK_CMD_LINE=""
    [[ -f "$1" ]] || return 1
    IFS= read -r QUICK_CMD_LINE <"$1" || [[ -n "$QUICK_CMD_LINE" ]]
}

# Whole file $1, into QUICK_CMD_TEXT. The prompt is one line as typed, but read
# it whole so nothing a run wrote is ever cut.
QUICK_CMD_TEXT=""
_quick_cmd_slurp() {
    QUICK_CMD_TEXT=""
    [[ -f "$1" ]] || return 1
    QUICK_CMD_TEXT=$(<"$1")
}

# Whether pid $1 is still a quick-cmd worker, not a later process that
# reused the number after the worker died without writing a status (a
# reboot, a SIGKILL): that run would otherwise spin in the header for good.
# Where /proc is missing the pid is trusted, as before. No fork: a read.
_quick_cmd_is_worker() {
    local -a argv=()
    [[ -r "/proc/$1/cmdline" ]] || return 0
    mapfile -d '' argv <"/proc/$1/cmdline" 2>/dev/null || return 0
    [[ "${argv[*]}" == *quick-cmd-exec* || "${argv[*]}" == *quick-exec* ]]
}

# State of run $1 into QUICK_CMD_STATE: running | ok | failed.
# A run with no status whose worker is gone died without writing a result
# (killed, machine rebooted): that is a failure, never "running" forever.
QUICK_CMD_STATE=""
quick_cmd_state() {
    local dir="$QUICK_CMD_DIR/$1"
    QUICK_CMD_STATE=failed
    if _quick_cmd_read "$dir/status"; then
        [[ "$QUICK_CMD_LINE" == ok ]] && QUICK_CMD_STATE=ok
        return 0
    fi
    if _quick_cmd_read "$dir/pid" && [[ "$QUICK_CMD_LINE" =~ ^[0-9]+$ ]] &&
        kill -0 "$QUICK_CMD_LINE" 2>/dev/null && _quick_cmd_is_worker "$QUICK_CMD_LINE"; then
        QUICK_CMD_STATE=running
        return 0
    fi
    # Just created: the worker has not written its pid yet.
    _quick_cmd_now
    if [[ ! -f "$dir/pid" ]] && _quick_cmd_read "$dir/started" &&
        [[ "$QUICK_CMD_LINE" =~ ^[0-9]+$ ]] && ((QUICK_CMD_NOW - QUICK_CMD_LINE < 10)); then
        QUICK_CMD_STATE=running
    fi
    return 0
}

# Opening the `:` prompt is noticing: the history is right there.
quick_cmd_mark_seen() {
    local id
    quick_cmd_list_runs
    for id in ${QUICK_CMD_IDS[@]+"${QUICK_CMD_IDS[@]}"}; do
        [[ -f "$QUICK_CMD_DIR/$id/seen" ]] && continue
        quick_cmd_state "$id"
        [[ "$QUICK_CMD_STATE" == failed ]] && : >"$QUICK_CMD_DIR/$id/seen" 2>/dev/null
    done
    return 0
}

# Keep the newest QUICK_CMD_KEEP runs. A run still going is never removed.
quick_cmd_prune() {
    local i id
    quick_cmd_list_runs
    for ((i = QUICK_CMD_KEEP; i < ${#QUICK_CMD_IDS[@]}; i++)); do
        id="${QUICK_CMD_IDS[$i]}"
        [[ -n "$id" && -d "$QUICK_CMD_DIR/$id" ]] || continue
        quick_cmd_state "$id"
        [[ "$QUICK_CMD_STATE" == running ]] && continue
        rm -rf -- "${QUICK_CMD_DIR:?}/$id"
    done
}

# Start a run: $1 instruction, $2 row id, $3 row label, $4 row dir.
# Echoes the run id. Returns at once — the worker runs in its own session
# (setsid), so neither the list loop nor quitting the Navigator waits for or
# stops it.
quick_cmd_start() {
    local text="$1" row_id="$2" row_label="$3" row_dir="$4"
    local base id dir exec_sh n=1
    exec_sh="${QUICK_CMD_EXEC:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/quick-cmd-exec.sh}"
    _quick_cmd_now
    _quick_cmd_strftime '%Y%m%d-%H%M%S' "$QUICK_CMD_NOW"
    # The list loop is one process, so two runs sent within a second share
    # time and pid. mkdir without -p claims the name; a taken one gets a
    # suffix, which still sorts after it.
    base="$QUICK_CMD_TIME-$$"
    id="$base"
    mkdir -p "$QUICK_CMD_DIR" || return 1
    until mkdir "$QUICK_CMD_DIR/$id" 2>/dev/null; do
        ((n++ < 100)) || return 1
        id="$base-$n"
    done
    dir="$QUICK_CMD_DIR/$id"
    printf '%s\n' "$text" >"$dir/prompt"
    printf '%s\t%s\t%s\n' "$row_id" "$row_label" "$row_dir" >"$dir/row"
    printf '%s\n' "$QUICK_CMD_NOW" >"$dir/started"
    # Every inherited descriptor closed or pointed away (3 included: a test
    # harness waits on it), so nothing the Navigator holds keeps it alive.
    setsid "$exec_sh" "$dir" </dev/null >/dev/null 2>&1 3>&- &
    disown $! 2>/dev/null || true
    quick_cmd_prune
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

QUICK_CMD_VIEW_FILE="${TOWER_NAV_STATE_DIR:-${CLAUDE_TOWER_NAV_STATE_DIR:-/tmp/claude-tower}}/quick_cmd_view"

# The run the view pane should show, into QUICK_CMD_VIEW_RUN ("" = none).
QUICK_CMD_VIEW_RUN=""
quick_cmd_view_run() {
    local pid run
    QUICK_CMD_VIEW_RUN=""
    _quick_cmd_read "$QUICK_CMD_VIEW_FILE" || return 1
    read -r pid run <<<"$QUICK_CMD_LINE"
    [[ "$pid" =~ ^[0-9]+$ && -n "$run" ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    [[ -d "$QUICK_CMD_DIR/$run" ]] || return 1
    QUICK_CMD_VIEW_RUN="$run"
}

# The list loop's pid. $$ is the script's own pid, which is the list loop:
# quick_cmd_view_set is never called from a subshell.
quick_cmd_view_set() {
    mkdir -p "${QUICK_CMD_VIEW_FILE%/*}" 2>/dev/null || true
    printf '%s %s\n' "$$" "$1" >"$QUICK_CMD_VIEW_FILE"
}

# Remove the file whoever wrote it: a new list loop starting up clears what
# a dead one left.
quick_cmd_view_clear() {
    rm -f "$QUICK_CMD_VIEW_FILE" 2>/dev/null || true
}

# Remove the file only if this list loop wrote it, so closing the prompt in a
# second Navigator never takes the view away from the one showing a run.
quick_cmd_view_clear_mine() {
    local pid run
    _quick_cmd_read "$QUICK_CMD_VIEW_FILE" || return 0
    read -r pid run <<<"$QUICK_CMD_LINE"
    [[ "$pid" == "$$" ]] && quick_cmd_view_clear
    return 0
}
