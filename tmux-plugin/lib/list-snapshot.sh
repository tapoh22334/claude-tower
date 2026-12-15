#!/usr/bin/env bash
# shellcheck shell=bash
# list-snapshot.sh - One read of the session server per list build (#97, #170).
#
# A list build asks the same questions of every session several times over:
# does its tmux session exist (get_display_state, get_wait_state), what is on
# Claude's pane (is_session_busy, get_wait_state, session_attention, the
# badges). Each answer was a tmux process of its own, three to five per
# session, and with 77 sessions a build started over 400 of them.
#
# tower_snapshot_take reads every tower_* session and its Claude pane in one
# tmux process, chaining the commands with ";". The answers sit in globals
# that the rest of the build reads, including from inside $(...): a subshell
# gets a copy of them, and nothing here is written after the snapshot is
# taken. Blank lines are left out of the pane text: no reader of a pane looks
# at them. tower_snapshot_drop throws them away; a process that keeps running
# after its build (the Navigator's list loop) must drop them, or a later
# action would read a pane from the past.
#
# Without a snapshot every reader asks tmux itself, as it always did: the
# single-session paths (tower list --id, the view, the actions) and the
# tests that stub session_tmux.

# Include guard - see common.sh.
[[ -n "${_TOWER_LIST_SNAPSHOT_LOADED:-}" ]] && return 0
_TOWER_LIST_SNAPSHOT_LOADED=1

# -g: this file is sourced inside functions in the tests, where a plain
# declare -A would make the arrays local to that function.
declare -gA TOWER_SNAP_PANE=()
declare -gA TOWER_SNAP_LIVE=()
# The live tower_* sessions in tmux's order, one per line.
TOWER_SNAP_NAMES=""
TOWER_SNAP_READY=""

tower_snapshot_drop() {
    _tower_cap_close
    TOWER_MEMO=()
    TOWER_HIST=()
    TOWER_HIST_READY=""
    TOWER_SNAP_PANE=()
    TOWER_SNAP_LIVE=()
    TOWER_SNAP_NAMES=""
    TOWER_SNAP_READY=""
}

# Take the snapshot. Call it bare, not under $(...): the result is globals.
#
# tmux stops a chain at the first command that fails, and a session can end
# between list-sessions and its capture. So each capture is bracketed by two
# marker lines; a session whose closing marker is missing is skipped, and the
# chain is run again from the session after it. A skipped session is left
# out of TOWER_SNAP_PANE, and readers then ask tmux for it themselves.
#
# The client hands the whole command line to the server in one message,
# which tmux caps at 16 KB, and with 77 sessions one chain was larger: tmux
# refused it and captured nothing. So the sessions go in batches.
TOWER_SNAP_BATCH="${TOWER_SNAP_BATCH:-20}"
tower_snapshot_take() {
    tower_snapshot_drop
    _tower_cap_open
    local names
    names=$(session_tmux list-sessions -F '#{session_name}' 2>/dev/null) || names=""
    local s
    local -a todo=()
    while IFS= read -r s; do
        [[ "$s" == tower_* ]] || continue
        TOWER_SNAP_LIVE[$s]=1
        TOWER_SNAP_NAMES+="$s"$'\n'
        todo+=("$s")
    done <<<"$names"

    local mark="@@tower-snap-$$-${RANDOM}@@" out line cur text tries=0
    local -a args=()
    local -A closed=()
    local -a batch=()
    while ((${#todo[@]} > 0 && tries < 200)); do
        tries=$((tries + 1))
        args=()
        batch=("${todo[@]:0:TOWER_SNAP_BATCH}")
        for s in "${batch[@]}"; do
            args+=(display-message -p "${mark} open ${s}" ";"
                capture-pane -p -t "=${s}:^" ";"
                display-message -p "${mark} close ${s}" ";")
        done
        out=$(session_tmux "${args[@]}" 2>/dev/null) || true
        cur="" text=""
        # Split, not read line by line (see tower_split_nonblank). Blank
        # lines go with it: no reader of a pane looks at them.
        tower_split_nonblank "$out"
        for line in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
            if [[ "$line" == "${mark} open "* ]]; then
                cur="${line#"${mark} open "}"
                text=""
            elif [[ "$line" == "${mark} close "* ]]; then
                if [[ -n "$cur" ]]; then
                    TOWER_SNAP_PANE[$cur]="${text%$'\n'}"
                    closed[$cur]=1
                fi
                cur=""
            elif [[ -n "$cur" ]]; then
                text+="$line"$'\n'
            fi
        done
        # The rest: past this batch, or past the session the chain stopped
        # on.
        local -a rest=()
        local past=0 i
        for ((i = 0; i < ${#todo[@]}; i++)); do
            s="${todo[i]}"
            if ((past || i >= ${#batch[@]})); then
                rest+=("$s")
            elif [[ -z "${closed[$s]:-}" ]]; then
                past=1
            fi
        done
        todo=("${rest[@]+"${rest[@]}"}")
    done
    TOWER_SNAP_READY=1
    return 0
}

# Is tmux session $1 live? From the snapshot when there is one (an exact
# name match), else has-session.
tower_session_live() {
    if [[ -n "$TOWER_SNAP_READY" ]]; then
        [[ -n "${TOWER_SNAP_LIVE[$1]:-}" ]]
        return
    fi
    session_tmux has-session -t "$1" 2>/dev/null
}

# Copy session $1's Claude pane from the snapshot into TOWER_PANE_TEXT.
# 1 when the snapshot has none (no snapshot, or the session was skipped):
# the caller then captures it itself. Call it bare.
TOWER_PANE_TEXT=""
tower_snapshot_pane() {
    TOWER_PANE_TEXT=""
    [[ -n "$TOWER_SNAP_READY" && -n "${TOWER_SNAP_PANE[$1]+set}" ]] || return 1
    TOWER_PANE_TEXT="${TOWER_SNAP_PANE[$1]}"
    return 0
}

# The non-blank lines of $1, into the array TOWER_LINES. Call it bare.
#
# Word splitting on newlines, not a read loop: read takes a here-string one
# byte per system call, and a pane is several kilobytes, so reading one line
# by line cost 10-15 ms a pane, two or three times a row. Splitting drops
# empty lines by itself (newline is IFS white space), which is what every
# caller wants. C locale: the bytes are only split, never interpreted, and
# bash walks them several times faster than as UTF-8.
declare -ga TOWER_LINES=()
tower_split_nonblank() {
    local IFS=$'\n' LC_ALL=C noglob=""
    [[ $- == *f* ]] && noglob=1
    set -f
    # shellcheck disable=SC2206 # word splitting is the point
    TOWER_LINES=($1)
    [[ -z "$noglob" ]] && set +f
    return 0
}

# Text $1 without its blank lines, into TOWER_NONBLANK (grep -v '^$' without
# the process). Call it bare.
TOWER_NONBLANK=""
tower_nonblank_lines() {
    tower_split_nonblank "$1"
    local IFS=$'\n'
    TOWER_NONBLANK="${TOWER_LINES[*]}"
    return 0
}

# ----------------------------------------------------------------------------
# Per-build memo (#97, #170)
#
# Inside a build every row asks the same few facts several times over: the
# conversation its pane runs (live_claude_id), its transcript
# (find_session_jsonl), the transcript's cwd and newest activity, its title.
# Each ask was a $(...) subshell, and on nuc11 a subshell costs 1.5-2 ms of
# CPU whatever runs in it: a 77-session build forked about 5,000 times.
#
# The memo keeps each answer for the rest of the build. It is filled through
# the public functions, so a test that stubs one still decides the answer,
# and it is only consulted while a snapshot is taken: outside a build every
# call asks afresh, as before. Filled in the calling shell, it serves the
# subshells forked after it; tower_memo_prefill fills it for every session
# up front, because the state pass runs in a process substitution whose own
# memo would be thrown away.
#
# Each helper sets one global and returns the wrapped function's status.
# Call them bare.
# ----------------------------------------------------------------------------
declare -gA TOWER_MEMO=()
MEMO_CID="" MEMO_JSONL="" MEMO_CWD="" MEMO_ACTIVITY="" MEMO_TITLE="" MEMO_CANON="" MEMO_PROOT=""

# _tower_memo KEY VAR CMD...: run CMD under $(...) once per build, keep
# "<status>:<output>".
_tower_memo() {
    local key="$1" var="$2" out rc=0
    shift 2
    if [[ -n "$TOWER_SNAP_READY" && -n "${TOWER_MEMO[$key]+set}" ]]; then
        out="${TOWER_MEMO[$key]}"
        rc="${out%%:*}"
        printf -v "$var" '%s' "${out:${#rc}+1}"
        return "$rc"
    fi
    tower_capture out "$@" 2>/dev/null || rc=$?
    [[ -n "$TOWER_SNAP_READY" ]] && TOWER_MEMO[$key]="${rc}:${out}"
    printf -v "$var" '%s' "$out"
    return "$rc"
}

_memo_cid() { _tower_memo "c:$1" MEMO_CID live_claude_id "$1"; }
_memo_jsonl() { _tower_memo "j:$1" MEMO_JSONL find_session_jsonl "$1"; }
_memo_cwd() { _tower_memo "w:$1" MEMO_CWD get_session_cwd "$1"; }
_memo_activity() { _tower_memo "a:$1" MEMO_ACTIVITY get_session_activity "$1"; }
_memo_title() { _tower_memo "t:$1" MEMO_TITLE get_session_title "$1"; }
_memo_canon() { _tower_memo "d:$1" MEMO_CANON canon_project_dir "$1"; }
_memo_project_root() { _tower_memo "r:$1" MEMO_PROOT project_root_dir "$1"; }

# Fill the memo for every session: its conversation, transcript, cwd and
# activity. Call it bare, after build_live_id_map and tower_snapshot_take.
tower_memo_prefill() {
    [[ -n "$TOWER_SNAP_READY" ]] || return 0
    local sid ids="" out
    local -a jsonls=()
    tower_capture out list_all_session_ids
    tower_split_nonblank "$out"
    for sid in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
        _memo_cid "$sid" || continue
        ids+="$MEMO_CID "
        _memo_jsonl "$MEMO_CID" || continue
        [[ -n "${TOWER_MEMO["a:$MEMO_JSONL"]+set}" ]] || jsonls+=("$MEMO_JSONL")
    done
    ((${#jsonls[@]})) && _tower_transcript_prefill "${jsonls[@]}"
    _tower_history_prefill "$ids"
    return 0
}

# The cwd and the activity of every transcript in $@, with one grep and one
# stat for all of them instead of one each per session: on nuc11 every
# external command costs 2-3 ms in a process this size. The answers are the
# ones get_session_cwd and get_session_activity give, written to the memo.
_tower_transcript_prefill() {
    local j f line out t name
    # cwd: the first "cwd" of each transcript, as get_session_cwd's
    # grep -o -m 1 (-m counts per file). Missing ones stay out of the memo
    # and are asked one by one.
    local -A cwd_of=()
    tower_capture out grep -o -m 1 -H '"cwd":"[^"]*"' -- "$@" 2>/dev/null || true
    tower_split_nonblank "$out"
    for line in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
        f="${line%%:\"cwd\":\"*}"
        [[ -n "${cwd_of[$f]+set}" ]] && continue
        t="${line:${#f}+8}"
        cwd_of[$f]="${t%\"}"
    done
    for j in "$@"; do
        if [[ -n "${cwd_of[$j]+set}" ]]; then
            TOWER_MEMO["w:$j"]="0:${cwd_of[$j]}"
        elif [[ -f "$j" ]]; then
            TOWER_MEMO["w:$j"]="1:"
        fi
    done

    # Activity: one stat over every session's files, the newest per session
    # worked out by awk. A session that ran many agents has thousands of
    # files (6,000 across nuc11's sessions), too many lines for bash to
    # walk. The files go in groups, one per transcript, each closed by the
    # capture directory, which exists and whose name nothing else has; awk
    # prints one newest mtime per group, in order.
    [[ -n "$TOWER_CAP_DIR" ]] || return 0
    local -a all=()
    for j in "$@"; do
        _session_activity_files "$j"
        all+=("${ACTIVITY_FILES[@]}" "$TOWER_CAP_DIR")
    done
    tower_capture out _tower_newest_per_group "$TOWER_CAP_DIR" "${all[@]}" || true
    tower_split_nonblank "$out"
    # A short answer (too many arguments for one stat, say) is not used:
    # each session then asks for its own.
    ((${#TOWER_LINES[@]} == $#)) || return 0
    local i=0
    for j in "$@"; do
        t="${TOWER_LINES[i]}"
        i=$((i + 1))
        [[ "$t" =~ ^[0-9]+$ ]] || continue
        TOWER_MEMO["a:$j"]="0:$t"
    done
    return 0
}

# stat -L every file in $2..., printing the newest mtime of each group of
# them closed by $1 (0 for a group none of whose files exist).
_tower_newest_per_group() {
    local sep="$1"
    shift
    stat -L -c '%Y %n' -- "$@" 2>/dev/null |
        awk -v sep="$sep" '{
            t = $1 + 0; n = $0; sub(/^[0-9]+ /, "", n)
            if (n == sep) { print m + 0; m = 0 } else if (t > m) m = t
        }'
    return 0
}

# The first prompts of every session in the build, from one pass over
# Claude's history file instead of a grep per session (the file is
# megabytes). Fills TOWER_HIST: id -> its first 5 history lines, the lines
# get_session_title's own grep -m 5 would have found. An id with no line
# gets "", so a lookup can tell "none" from "not prefilled".
declare -gA TOWER_HIST=()
TOWER_HIST_READY=""
_tower_history_prefill() {
    TOWER_HIST=()
    TOWER_HIST_READY=""
    # No "--" before the file: mawk takes it for a file name. The path is
    # absolute, so it cannot pass for an option.
    [[ -n "$TOWER_SNAP_READY" && -f "${CLAUDE_HISTORY_FILE:-}" ]] || return 0
    local id line out
    for id in $1; do TOWER_HIST[$id]=""; done
    # The sessionId field is the only unescaped "sessionId":" in a line (a
    # quote inside the prompt text is escaped), so it is the field grep -F
    # matched on.
    out=$(awk -v ids="$1" '
        BEGIN { n = split(ids, a, " "); for (i = 1; i <= n; i++) want[a[i]] = 1 }
        match($0, /"sessionId":"[^"]*"/) {
            id = substr($0, RSTART + 13, RLENGTH - 14)
            if ((id in want) && c[id] < 5) { c[id]++; print id "\t" $0 }
        }' "$CLAUDE_HISTORY_FILE" 2>/dev/null) || return 0
    tower_split_nonblank "$out"
    for line in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
        id="${line%%$'\t'*}"
        TOWER_HIST[$id]+="${line:${#id}+1}"$'\n'
    done
    TOWER_HIST_READY=1
    return 0
}

# ----------------------------------------------------------------------------
# Fork-free command substitution (#97)
#
# tower_capture VAR CMD...: VAR=$(CMD...) without the fork. The command runs
# in this shell with its output sent to a file, which is then read back. On
# nuc11 a fork costs 1.5-2 ms of CPU however little the function does, and
# the list build composed each row through a dozen of them; a write and a
# read of a small file cost microseconds.
#
# What changes against $(...): the command's global assignments are no
# longer thrown away with a subshell. Use it only for functions whose
# results are their output and whose other writes are harmless (the per-row
# helpers of the list build). The status is the command's, as with
# VAR=$(...), and trailing newlines are dropped as $(...) drops them.
#
# The files live in a directory per build (tower_snapshot_take makes it,
# tower_snapshot_drop removes it); outside a build tower_capture is plain
# $(...). A nested capture uses the next file, by depth, and a subshell
# its own, by BASHPID.
# ----------------------------------------------------------------------------
TOWER_CAP_DIR=""
TOWER_CAP_DEPTH=0

_tower_cap_open() {
    # tmpfs when there is one: on nuc11's ext4 /tmp a write and read back
    # took 255 us, in /run/user 37 us.
    local base d p
    if [[ -n "${XDG_RUNTIME_DIR:-}" && -d "$XDG_RUNTIME_DIR" && -w "$XDG_RUNTIME_DIR" ]]; then
        base="$XDG_RUNTIME_DIR/claude-tower-cap"
    else
        base="${TOWER_NAV_STATE_DIR:-/tmp/claude-tower}/cap"
    fi
    TOWER_CAP_DIR=""
    # A process that died mid-build left its directory behind.
    for d in "$base"/*; do
        [[ -d "$d" ]] || continue
        p="${d##*/}"
        [[ "$p" =~ ^[0-9]+$ ]] && kill -0 "$p" 2>/dev/null && continue
        rm -rf -- "$d" 2>/dev/null || true
    done
    mkdir -p "$base/$BASHPID" 2>/dev/null && TOWER_CAP_DIR="$base/$BASHPID"
    return 0
}

_tower_cap_close() {
    # Only the process that made it removes it: a subshell of the build
    # (the state pass) inherits the name.
    [[ -n "$TOWER_CAP_DIR" && "${TOWER_CAP_DIR##*/}" == "$BASHPID" ]] &&
        rm -rf -- "$TOWER_CAP_DIR" 2>/dev/null
    TOWER_CAP_DIR=""
    return 0
}

tower_capture() {
    local __tc_var="$1" __tc_rc=0 __tc_file __tc_out=""
    shift
    if [[ -z "$TOWER_CAP_DIR" ]]; then
        __tc_out=$("$@") || __tc_rc=$?
        printf -v "$__tc_var" '%s' "$__tc_out"
        return "$__tc_rc"
    fi
    TOWER_CAP_DEPTH=$((TOWER_CAP_DEPTH + 1))
    __tc_file="$TOWER_CAP_DIR/$BASHPID.$TOWER_CAP_DEPTH"
    "$@" >"$__tc_file" || __tc_rc=$?
    TOWER_CAP_DEPTH=$((TOWER_CAP_DEPTH - 1))
    IFS= read -r -d '' __tc_out <"$__tc_file" || true
    local LC_ALL=C
    while [[ "$__tc_out" == *$'\n' ]]; do __tc_out="${__tc_out%$'\n'}"; done
    printf -v "$__tc_var" '%s' "$__tc_out"
    return "$__tc_rc"
}
