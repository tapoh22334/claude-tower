#!/usr/bin/env bash
# shellcheck shell=bash
# stop-done.sh - Stop the processes of a done session, keep its row (#271).
# Sourced by common.sh.
#
# A session marked done keeps its claude, its MCP servers and their memory
# until somebody removes the row. Stopping is what makes the row cheap: the
# registry entry, the mark, the summary and the transcript stay, so the
# session is dormant and done, and opening it resumes the conversation.
#
# Nothing is stopped that would be lost by it. Whatever cannot be told counts
# as a reason to keep it: a process that stays costs memory, one stopped at
# the wrong moment costs work.
#
#   rest/<id>      a session to stop once it may be; holds why it is not yet
#                  ("" while it only waits for quiet). scripts/stop-watch.sh
#                  looks at these and at no other session.
#   pending/<id>   "<time> <background> <schedules>", 1, 0 or - (not told),
#                  from the hook at the end of a turn
#   locks/<id>     held while a session is stopped, or started to be sent to;
#                  its mtime is when the person last opened it
#
# In directories of their own, as lib/events.sh explains.
#
#   CLAUDE_TOWER_STOP_DONE=0      never stop a session because it is done
#   CLAUDE_TOWER_STOP_QUIET       seconds without a change first (60)
#   CLAUDE_TOWER_STOP_INTERVAL    seconds between two looks (20)

TOWER_STOP_WATCH="$(cd "${BASH_SOURCE[0]%/*}/../scripts" && pwd)/stop-watch.sh"

# A reopened session is one the person came back to: leave it this long.
STOP_REOPENED_QUIET=1800
# A turn or a background task the hook reported counts this long without another
# word; after that the screen and the processes decide.
STOP_TASK_TRUST=21600

stop_done_enabled() { [[ "${CLAUDE_TOWER_STOP_DONE:-1}" != 0 ]]; }

# --- the queue -------------------------------------------------------------------

# Why session $1 is still running, into REST_WHY ("" when it is only waiting);
# fails when Tower is not going to stop it by itself. No fork.
REST_WHY=""
rest_read() {
    REST_WHY=""
    [[ -f "${TOWER_METADATA_DIR}/rest/$1" ]] || return 1
    IFS= read -r REST_WHY <"${TOWER_METADATA_DIR}/rest/$1" 2>/dev/null || true
}

rest_write() {
    local dir="${TOWER_METADATA_DIR}/rest" tmp
    if rest_read "$1" && [[ "$REST_WHY" == "$2" ]]; then return 0; fi
    [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") 2>/dev/null || return 1
    tmp="$dir/.$1.$BASHPID"
    { printf '%s\n' "$2" >"$tmp" && mv -f "$tmp" "$dir/$1"; } 2>/dev/null
}

rest_drop() { rm -f "${TOWER_METADATA_DIR}/rest/$1" 2>/dev/null || true; }

# Session $1 is done and runs: have it stopped once it may be.
stop_done_queue() {
    stop_done_enabled || return 0
    rest_write "$1" "" || return 0
    stop_done_watch
}

# Start the watcher. A second one exits at once.
stop_done_watch() {
    # As group_notices_start: its own session, and no inherited descriptor.
    setsid "$TOWER_STOP_WATCH" </dev/null >/dev/null 2>&1 3>&- 4>&- 7>&- 9>&- &
    disown $! 2>/dev/null || true
    return 0
}

stop_done_forget() {
    rest_drop "$1"
    rm -f "${TOWER_METADATA_DIR}/pending/$1" "${TOWER_METADATA_DIR}/locks/$1" 2>/dev/null || true
}

# --- one at a time ---------------------------------------------------------------

# Take the lock of session $1 on descriptor 7, waiting up to $2 seconds. What
# is started while it is held must not inherit it: 7>&-.
session_lock() {
    local dir="${TOWER_METADATA_DIR}/locks"
    command -v flock >/dev/null 2>&1 || return 1
    [[ -d "$dir" ]] || (umask 077 && mkdir -p "$dir") 2>/dev/null || return 1
    # Made with an old time: taking the lock is not the person opening it.
    [[ -e "$dir/$1" ]] || touch -d @0 "$dir/$1" 2>/dev/null
    { exec 7>>"$dir/$1"; } 2>/dev/null || return 1
    flock -w "$2" 7
}

session_unlock() { exec 7>&-; }

# Something is done with session $1 now: that counts as a change of it.
session_touch() { touch "${TOWER_METADATA_DIR}/locks/$1" 2>/dev/null || true; }

# The person opens done session $1: let a stop under way end first, so that
# what follows sees the session as it is. $2 is run when that takes a moment.
session_open_begin() {
    is_session_done "$1" && command -v flock >/dev/null 2>&1 || return 0
    if ! session_lock "$1" 0; then
        session_unlock
        [[ -z "${2:-}" ]] || "$2"
        session_lock "$1" 15 || true
    fi
    session_touch "$1"
    session_unlock
}

# --- may it be stopped? ----------------------------------------------------------

# Schedules in transcript $1 that end with the process, into SCHEDULED (1/0).
# $2 = 1 leaves CronCreate out: the hook has told. A one-time schedule that has
# run still counts, for nothing in the transcript says it ran.
# Only the call itself counts. The tool's name also stands in the lists of
# tools, in the record of its result, and in whatever text quotes it.
SCHEDULED=0
transcript_schedules_set() {
    local jsonl="$1" skip_cron="${2:-0}" out line n t delay
    local cron=0 watch=0 wake="" now
    local -A seen=()
    SCHEDULED=0
    out=$(LC_ALL=C grep -aE '"type":"tool_use","id":"[^"]+","name":"(CronCreate|CronDelete|ScheduleWakeup|[A-Za-z0-9_-]*__(un)?watch)"' "$jsonl" 2>/dev/null |
        LC_ALL=C grep -aoE '"type":"tool_use","id":"[^"]+","name":"(CronCreate|CronDelete|ScheduleWakeup|[A-Za-z0-9_-]*__(un)?watch)"|"delaySeconds":[0-9]+|"stop":true|"timestamp":"[^"]+"') || out=""
    while IFS= read -r line; do
        case "$line" in
            '"type":'*)
                n="${line##*\"name\":\"}"
                n="${n%\"}"
                t="${line#*\"id\":\"}"
                t="${t%%\"*}"
                if [[ -n "${seen[$t]+set}" ]]; then
                    n=""
                    continue
                fi
                seen[$t]=1
                case "$n" in
                    CronCreate) cron=$((cron + 1)) ;;
                    # Never below none: a deletion tried twice, or of nothing,
                    # must not hide the next one that is made.
                    CronDelete) cron=$((cron > 0 ? cron - 1 : 0)) ;;
                    *__unwatch) watch=$((watch > 0 ? watch - 1 : 0)) ;;
                    *__watch) watch=$((watch + 1)) ;;
                    ScheduleWakeup)
                        wake="" delay=3600
                        ;;
                esac
                ;;
            '"delaySeconds":'*) [[ "${n:-}" == ScheduleWakeup ]] && delay="${line#*:}" ;;
            '"stop":true') [[ "${n:-}" == ScheduleWakeup ]] && delay=0 ;;
            '"timestamp":'*)
                [[ "${n:-}" == ScheduleWakeup ]] || continue
                t="${line#*:\"}"
                t=$(date -d "${t%\"}" +%s 2>/dev/null) || t=0
                if ((delay > 0 && t > 0)); then wake=$((t + delay + 300)); else wake=0; fi
                n=""
                ;;
        esac
    done <<<"$out"
    printf -v now '%(%s)T' -1
    if ((skip_cron)); then cron=0; fi
    if ((cron > 0 || watch > 0)) || [[ -n "$wake" && "$wake" -gt "$now" ]]; then SCHEDULED=1; fi
}

# What the last end of a turn said, into PENDING_TASKS and PENDING_CRONS (1, 0
# or "" when unknown). Only while nothing has happened since: an interrupted
# turn or a restart leaves an older answer behind. Reads HOOK_TS.
PENDING_TASKS="" PENDING_CRONS="" PENDING_AT=0
_pending_read() {
    local at="" tasks="" crons="" f="${TOWER_METADATA_DIR}/pending/$1"
    PENDING_TASKS="" PENDING_CRONS="" PENDING_AT=0
    [[ -s "$f" ]] || return 0
    read -r at tasks crons <"$f" 2>/dev/null
    [[ -n "$at" && "$at" == "$HOOK_TS" ]] || return 0
    PENDING_AT="${at%.*}"
    [[ "$tasks" == [01] ]] && PENDING_TASKS="$tasks"
    [[ "$crons" == [01] ]] && PENDING_CRONS="$crons"
    return 0
}

# Does Claude's mode line count something at work, as in "· 2 shells" or
# "· 1 background task"? "← 5 agents" and "PR #165" are not such counts. Only
# below the last rule: above it is what Claude wrote.
_mode_line_counts_work() {
    local LC_ALL=C line last=-1 i
    local count_re='· [0-9]+ [A-Za-z][A-Za-z0-9 ,]*( ·| *$)'
    tower_split_nonblank "$1"
    for i in "${!TOWER_LINES[@]}"; do
        [[ "${TOWER_LINES[i]}" == ─* && -z "${TOWER_LINES[i]//─/}" ]] && last=$i
    done
    ((last >= 0)) || return 1
    for ((i = last + 1; i < ${#TOWER_LINES[@]}; i++)); do
        line="${TOWER_LINES[i]}"
        [[ "$line" =~ $count_re ]] && return 0
    done
    return 1
}

# Is a turn's timer on screen $1, as in "✻ Baking… (2m 3s · thinking)"? The
# list's scanner wants a token count in it, which long thinking does not show;
# a missed spinner there is a wrong mark, here it is a lost turn.
_turn_timer_shown() {
    local LC_ALL=C re=$'(^|\n)[^ \n]+ [^\n(]*… \\(([0-9]+h )?([0-9]+m )?[0-9]+s ·'
    [[ "$1" =~ $re ]]
}

# Processes under pid $1, itself included, into PROC_TREE ("<pid> <args>").
PROC_TREE=""
_proc_tree_set() {
    PROC_TREE=$(ps -eo pid=,ppid=,args= 2>/dev/null | awk -v root="$1" '
        { pid = $1; up[pid] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); args[pid] = $0 }
        END {
            for (p in up) {
                q = p; n = 0
                while (q != root && (q in up) && n++ < 64) q = up[q]
                if (q == root) print p, args[p]
            }
        }')
    [[ -n "$PROC_TREE" ]]
}

# May the processes of done session $1 end now? Into STOP_WHY and STOP_KIND:
#   ""      yes
#   quiet   something changed a moment ago; it only has to wait
#   turn    Claude is in the middle of a turn
#   held    something would be lost; STOP_WHY says what, in the words shown to
#           the person (value/013-stop-done-sessions/intent.md)
#   never   it could not be opened again
# $2 = now: do not ask for quiet. Call it bare, after build_live_id_map.
STOP_WHY="" STOP_KIND="" STOP_PANE_PID=""
stop_check() {
    STOP_KIND=held
    _stop_check_live "$@" || return 0
    # The transcript can be hundreds of megabytes, so it is searched last,
    # and the screen is looked at again after.
    transcript_schedules_set "$STOP_JSONL" "${PENDING_CRONS:+1}"
    if ((SCHEDULED)); then
        STOP_WHY="a scheduled prompt or a watch is still set"
        return 0
    fi
    _stop_check_live "$@" || return 0
    STOP_KIND="" STOP_WHY=""
}

STOP_JSONL=""
_stop_check_live() {
    local id="$1" when="${2:-}" facts attached created seen windows panes text styled cwd
    local now last at quiet opened t
    STOP_WHY="" STOP_JSONL="" STOP_PANE_PID=""

    # Only the words are kept: a field is never empty here.
    facts=$(session_tmux display-message -p -t "=$id:^" \
        '#{session_attached} #{session_created} 0#{session_last_attached} #{session_windows} #{window_panes} #{pane_pid}' 2>/dev/null)
    read -r attached created seen windows panes STOP_PANE_PID <<<"$facts"
    if ! [[ "$STOP_PANE_PID" =~ ^[0-9]+$ ]] ||
        ! text=$(session_tmux capture-pane -p -t "=$id:^" 2>/dev/null) ||
        ! styled=$(session_tmux capture-pane -e -p -t "=$id:^" 2>/dev/null); then
        STOP_WHY="Tower cannot read its screen"
        return 1
    fi

    _memo_cid "$id"
    if ! _memo_jsonl "$MEMO_CID"; then
        STOP_KIND=never STOP_WHY="it could not be reopened: its transcript or directory is gone"
        return 1
    fi
    STOP_JSONL="$MEMO_JSONL"
    cwd=$(get_session_cwd "$STOP_JSONL") || cwd=""
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        STOP_KIND=never STOP_WHY="it could not be reopened: its transcript or directory is gone"
        return 1
    fi

    printf -v now '%(%s)T' -1
    session_attention "$id" active "$text"
    # "working" is taken back by the end of the turn, an interruption or the
    # end of claude, so it stands for hours here, not for the list's minutes.
    if { [[ "$HOOK_STATE" == working ]] && ((now - HOOK_TS_S < STOP_TASK_TRUST)); } ||
        _turn_timer_shown "$text"; then
        [[ "$ATTENTION" == needs_approval ]] || ATTENTION=working
    fi
    case "$ATTENTION" in
        needs_approval)
            STOP_WHY="a question on its screen waits for your answer"
            return 1
            ;;
        working)
            STOP_KIND=turn STOP_WHY="it is in the middle of a turn"
            return 1
            ;;
    esac
    if ! pane_input_set "$styled"; then
        STOP_WHY="Tower cannot read its screen"
        return 1
    fi
    # Ctrl+S puts the text aside: the input is empty, the text is not sent.
    if [[ -n "${PANE_INPUT//[[:space:]]/}" || "$text" == *" Stashed ("* ]]; then
        STOP_WHY="its input holds text that was not sent"
        return 1
    fi

    _pending_read "$id"
    # When claude has ended, its last screen stays. A shell alone can go; with
    # another program in it, the screen says nothing about that program.
    if ! _proc_tree_set "$STOP_PANE_PID" ||
        { [[ "$PROC_TREE" == *$'\n'* ]] && ! _has_claude "$PROC_TREE"; }; then
        STOP_WHY="Tower cannot read its screen"
        return 1
    fi
    if [[ "$ATTENTION" == background || "$PROC_TREE" == *"/shell-snapshots/"* ]] ||
        ((ATTENTION_SHELLS > 0 || ATTENTION_AGENTS > 0)) ||
        _mode_line_counts_work "$text" ||
        { [[ "$PENDING_TASKS" == 1 ]] && ((now - PENDING_AT < STOP_TASK_TRUST)); }; then
        STOP_WHY="a background task has not finished"
        return 1
    fi
    if ((attached > 0)); then
        STOP_WHY="a terminal has it open"
        return 1
    fi
    if ((windows > 1 || panes > 1)); then
        STOP_WHY="it has another pane or window"
        return 1
    fi
    if [[ "$PENDING_CRONS" == 1 ]]; then
        STOP_WHY="a scheduled prompt or a watch is still set"
        return 1
    fi

    opened=$(stat -c %Y "${TOWER_METADATA_DIR}/locks/$id" 2>/dev/null) || opened=0
    if [[ "$when" == now ]]; then
        # Opened or sent to a moment ago: its screen may not show it yet.
        ((now - opened >= 10)) && return 0
        STOP_KIND=quiet
        return 1
    fi
    at=$(session_done_at "$id")
    quiet="${CLAUDE_TOWER_STOP_QUIET:-60}"
    if [[ "$quiet" =~ ^[0-9]+$ ]]; then quiet=$((10#$quiet)); else quiet=60; fi
    # Started after it was marked: the person came back to it.
    if ((created > at)); then quiet=$STOP_REOPENED_QUIET; fi
    last=$(get_session_activity "$STOP_JSONL")
    [[ "$last" =~ ^[0-9]+$ ]] || last=$now
    seen=$((10#$seen))
    for t in "$at" "$HOOK_TS_S" "$seen" "$opened" "$created"; do
        if ((t > last)); then last=$t; fi
    done
    if ((now - last < quiet)); then
        STOP_KIND=quiet
        return 1
    fi
    return 0
}

# --- stopping --------------------------------------------------------------------

# Stop session $1 if it may be. Sets STOP_KIND and STOP_WHY as stop_check
# does; succeeds when it is stopped. $2 = now: as for stop_check.
session_stop() {
    local rc=0
    if ! session_lock "$1" 5; then
        session_unlock
        STOP_KIND=quiet STOP_WHY=""
        return 1
    fi
    _session_stop_locked "$@" || rc=$?
    session_unlock
    return "$rc"
}

_session_stop_locked() {
    local id="$1" i pid args left procs=""
    # Again, now that the lock is held: what was sent meanwhile took the mark off.
    if ! session_done_current "$id"; then
        STOP_KIND=quiet STOP_WHY=""
        return 1
    fi
    # tmux knows when a terminal opened it, not when it left: note each look
    # that finds one, so that the quiet minute starts after the last.
    if [[ "$(session_tmux display-message -p -t "=$id:^" '#{session_attached}' 2>/dev/null)" == [1-9]* ]]; then
        session_touch "$id"
    fi
    stop_check "$@"
    [[ -z "$STOP_KIND" ]] || return 1
    # A pid with its start time: the pid alone can be given to another.
    while read -r pid args; do
        if _has_claude "$args"; then procs+="$pid $(_proc_started "$pid")"$'\n'; fi
    done <<<"$PROC_TREE"
    if ! session_tmux kill-session -t "=$id" 2>/dev/null; then
        STOP_KIND=held STOP_WHY="tmux could not end it"
        return 1
    fi
    # Resuming while the old claude still runs would put two on one
    # transcript, so the session counts as stopped once it has gone. It gets
    # SIGHUP from tmux and takes a second or two.
    for ((i = 0; i < 100; i++)); do
        left=""
        while read -r pid args; do
            [[ -n "$args" && "$(_proc_started "$pid")" == "$args" ]] && left+="$pid "
        done <<<"$procs"
        [[ -n "$left" ]] || break
        if ((i == 90)); then
            # shellcheck disable=SC2086
            kill -TERM $left 2>/dev/null || true
        fi
        sleep 0.1 7>&-
    done
    [[ -z "$left" ]] || _log_to_file "WARN" "Still running after $id was stopped: pid $left"
    hook_state_clear "$id"
    rm -f "${TOWER_METADATA_DIR}/pending/$id" 2>/dev/null || true
    rest_drop "$id"
    session_event stopped "$id"
    return 0
}

_proc_started() {
    local at
    at=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null) && echo "$at"
}

# Is there a claude as Tower starts it among the command lines $1? By the
# flags, not the id: after a /clear it runs another conversation than the one
# it was started with.
_has_claude() {
    [[ "$1" =~ \ --(resume|session-id)\ [0-9a-f]{8}-[0-9a-f-]{27} ]]
}

# --- starting it again to send to it ---------------------------------------------

# "Resume from summary, or the full session?" on screen $1: the number of the
# full one, into RESUME_FULL_KEY. Fails when the question is not there.
RESUME_FULL_KEY=""
_resume_question_set() {
    local line
    RESUME_FULL_KEY=""
    [[ "$1" == *"Resume from summary"* ]] || return 1
    while IFS= read -r line; do
        if [[ "$line" =~ ([0-9])\.\ *"Resume full session" ]]; then
            RESUME_FULL_KEY="${BASH_REMATCH[1]}"
            return 0
        fi
    done <<<"$1"
    return 1
}

# Was session $1 opened within the last minute, and shows no input yet?
session_coming_up() {
    local at now
    at=$(stat -c %Y "${TOWER_METADATA_DIR}/locks/$1" 2>/dev/null) || return 1
    printf -v now '%(%s)T' -1
    ((now - at < 60)) || return 1
    ! pane_input_set "$(session_tmux capture-pane -e -p -t "=$1:^" 2>/dev/null)"
}

# Start stopped session $1 and wait until its input is there and empty.
# Fails with the reason in START_WHY; the session is then left running.
#   CLAUDE_TOWER_SEND_START_TIMEOUT  seconds to wait (60)
START_WHY=""
session_start_for_send() {
    local id="$1" limit="${CLAUDE_TOWER_SEND_START_TIMEOUT:-60}" end screen kind="" asked=0 ready=0
    START_WHY=""
    # Running already: somebody opened it a moment ago.
    if ! session_tmux has-session -t "=$id" 2>/dev/null && ! restore_session "$id" >&2 7>&-; then
        START_WHY="it could not be started"
        return 1
    fi
    end=$((SECONDS + limit))
    while ((SECONDS < end)); do
        sleep 0.5 7>&-
        screen=$(session_tmux capture-pane -e -p -t "=$id:^" 2>/dev/null) || continue
        # Only without an input: a conversation can hold these words too.
        if ! pane_input_set "$screen" &&
            _resume_question_set "$(session_tmux capture-pane -p -t "=$id:^" 2>/dev/null)"; then
            session_tmux send-keys -t "=$id:^" "$RESUME_FULL_KEY" 2>/dev/null
            sleep 1 7>&-
            continue
        fi
        kind=$(get_wait_state "$id" 2>/dev/null) || kind=""
        if [[ "$kind" == permission || "$kind" == question ]]; then
            ready=0
            # The folder-trust dialog is answered by trust-watch.sh.
            asked=$((asked + 1))
            if ((asked >= 10)); then
                START_WHY="it shows a question"
                return 1
            fi
        elif pane_input_empty "$screen"; then
            # Twice: the first frame can be drawn before a dialog.
            ready=$((ready + 1))
            if ((ready >= 2)); then return 0; fi
        else
            ready=0
        fi
    done
    START_WHY="its input did not appear within $limit seconds"
    return 1
}
