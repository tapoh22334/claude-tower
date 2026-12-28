#!/usr/bin/env bash
# claude-sessions.sh - Derive session facts from Claude Code's own transcripts
#
# Claude Code writes transcripts to:
#   $CLAUDE_PROJECTS_DIR/<slug>/<sessionId>.jsonl        top-level sessions
#   $CLAUDE_PROJECTS_DIR/<slug>/<sessionId>/subagents/   subagent transcripts
#
# Slug dirs start with "-" (cwd starts with "/"), so every grep/stat on
# these paths must use absolute paths and the "--" separator.
# grep -o / -m are GNU extensions; keep flags separated (no -om1).

# Include guard — see common.sh for why this matters.
[[ -n "${_TOWER_CLAUDE_SESSIONS_LOADED:-}" ]] && return 0
_TOWER_CLAUDE_SESSIONS_LOADED=1

# The build's snapshot, memo and fork-free capture. Sourced here too, not
# only from common.sh: some callers (and tests) source this file alone.
# shellcheck source=list-snapshot.sh
source "${BASH_SOURCE[0]%/*}/list-snapshot.sh"

CLAUDE_PROJECTS_DIR="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
CLAUDE_HISTORY_FILE="${CLAUDE_HISTORY_FILE:-$HOME/.claude/history.jsonl}"
CLAUDE_LIVE_SESSIONS_DIR="${CLAUDE_LIVE_SESSIONS_DIR:-$HOME/.claude/sessions}"
TOWER_BUSY_WINDOW="${TOWER_BUSY_WINDOW:-45}"

# Slugify a cwd the way Claude Code names its project dirs: every "/" (and
# other non-alnum run) becomes "-", so "/home/dev/working/foo" becomes
# "-home-dev-working-foo". Used to tell a session's canonical transcript
# (the one under the slug matching its own launch cwd) from stray copies.
_cwd_to_slug() {
    local cwd="$1"
    # Claude replaces every non-alphanumeric character with a single dash.
    # Done with bash's own substitution rather than sed: this sits on the
    # list-rebuild path, where every external command is a fork+exec.
    local slug="${cwd//[^a-zA-Z0-9]/-}"
    printf '%s\n' "$slug"
}


# Find the transcript for a Claude session ID (without tower_ prefix).
# Output: absolute path. Returns 1 if not found.
#
# The same sessionId can have a transcript under MORE THAN ONE slug dir
# (a session that cd'd between projects, or worktree/scratchpad slugs whose
# path doesn't match the recorded cwd). A plain glob returns whichever the
# shell expands first — arbitrary sort order, not the real launch dir — so
# the list would group the session under the wrong directory header.
#
# Resolve deterministically toward the CANONICAL transcript:
#   1. the candidate whose slug basename equals its own recorded launch cwd
#      slugified (i.e. the transcript that actually belongs to that dir);
#   2. failing that, the newest one by mtime (the session's latest home).
# A single candidate is returned as-is without any extra stat/grep cost.
find_session_jsonl() {
    local session_id="$1"
    local f
    local -a candidates=()
    for f in "$CLAUDE_PROJECTS_DIR"/*/"${session_id}".jsonl; do
        [[ -f "$f" ]] || continue
        candidates+=("$f")
    done

    case ${#candidates[@]} in
        0) return 1 ;;
        1) echo "${candidates[0]}"; return 0 ;;
    esac

    # Multiple slugs hold this sessionId. Prefer the one whose slug matches
    # the transcript's own launch cwd.
    local slug cwd
    for f in "${candidates[@]}"; do
        slug="${f%/*}"
        slug="${slug##*/}"
        cwd=$(get_session_cwd "$f" 2>/dev/null) || continue
        [[ -z "$cwd" ]] && continue
        if [[ "$slug" == "$(_cwd_to_slug "$cwd")" ]]; then
            echo "$f"
            return 0
        fi
    done

    # No slug matched its own cwd — fall back to the newest transcript.
    local newest="" newest_mtime=-1 mtime
    for f in "${candidates[@]}"; do
        mtime=$(stat -c %Y -- "$f" 2>/dev/null) || continue
        if ((mtime > newest_mtime)); then
            newest_mtime=$mtime
            newest="$f"
        fi
    done
    [[ -n "$newest" ]] && { echo "$newest"; return 0; }

    # stat failed for all; return the first candidate so callers still work.
    echo "${candidates[0]}"
    return 0
}

# First "cwd" value in a transcript (= launch dir; matches --resume scope
# and the slug). cwd can change mid-session via cd; first occurrence wins.
# Returns 1 if the transcript has no cwd line (session died at startup).
get_session_cwd() {
    local jsonl="$1"
    [[ -f "$jsonl" ]] || return 1
    local match
    match=$(grep -o -m 1 '"cwd":"[^"]*"' -- "$jsonl" 2>/dev/null) || return 1
    match="${match#\"cwd\":\"}"
    echo "${match%\"}"
}

# Session has at least one real message (filters empty shells)
session_has_messages() {
    local jsonl="$1"
    grep -q -m 1 -E '"type":"(user|assistant)"' -- "$jsonl" 2>/dev/null
}

# Newest activity epoch across the transcript, its subagents, and its
# background-agent outputs. Background Agent runs write outside the projects
# dir (under $TMPDIR/claude-<uid>/<slug>/<id>/tasks/) while the parent
# transcript idles — checking only the jsonl would show a working session
# as idle.
#
# Only the symlinks in tasks/ count: those are agent runs, pointing at the
# agent's transcript — usually under this session's subagents/ (already in
# the batch), but a forked or resumed session's link can point into another
# session's. stat follows them (-L): the link's own mtime is only when the
# agent started. Regular files there are background shell output — a
# dev server or a stuck polling loop writes one for as long as it runs, with
# Claude idle at the prompt, and counting them kept such a session spinning
# indefinitely (#85).
get_session_activity() {
    local jsonl="$1"
    local latest=0
    _session_activity_files "$jsonl"
    local -a batch=("${ACTIVITY_FILES[@]}")

    # One stat for the whole batch instead of one per file. A busy session can
    # own dozens of subagent and task files, and statting them individually was
    # the single largest source of processes in a rebuild (measured: 1,131 of
    # 1,614 execve calls across 19 sessions).
    # Captured and split rather than read from a pipe line by line, which
    # takes a byte per system call (lib/list-snapshot.sh).
    local t out=""
    tower_capture out stat -L -c %Y -- "${batch[@]}" 2>/dev/null || true
    tower_split_nonblank "$out"
    for t in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
        [[ "$t" =~ ^[0-9]+$ ]] || continue
        ((t > latest)) && latest=$t
    done

    echo "$latest"
}

# The files whose newest mtime is a transcript's activity, into the array
# ACTIVITY_FILES: the transcript, its subagents' transcripts and its live
# background-agent outputs. Shared by get_session_activity and the list
# build's one stat for every session (tower_memo_prefill). Call it bare.
declare -ga ACTIVITY_FILES=()
_session_activity_files() {
    local jsonl="$1" f
    ACTIVITY_FILES=("$jsonl")

    # Path arithmetic with bash's own operators. dirname/basename here cost
    # three forks per session, and this runs for every row of every rebuild.
    local dir="${jsonl%/*}"
    local base="${jsonl##*/}"
    local session_id="${base%.jsonl}"
    local slug="${dir##*/}"

    # nullglob rather than a test per file: a session that ran many agents
    # has thousands of these, and a [[ -f ]] on each was a stat call apiece.
    local nullglob=""
    shopt -q nullglob && nullglob=1
    shopt -s nullglob
    local -a subs=("${dir}/${session_id}/subagents"/*.jsonl)
    [[ -n "$nullglob" ]] || shopt -u nullglob
    ACTIVITY_FILES+=("${subs[@]+"${subs[@]}"}")

    for f in "${TMPDIR:-/tmp}/claude-${EUID}/${slug}/${session_id}/tasks"/*.output; do
        [[ -L "$f" && -f "$f" ]] && ACTIVITY_FILES+=("$f")
    done
    return 0
}

# Every capture of Claude's pane below targets "<session>:^", the session's
# first window, where new-session started Claude. A bare session target
# means the CURRENT window, and Tile adds its own window to a
# tower_* session and make it current, so a bare target read the view
# instead of Claude. ":^" rather than ":0": base-index is the user's to
# set, and a window name after ":" has been mangled before. Written inline,
# not through a helper: $(...) would fork once per row per rebuild.

# Is Claude's own working indicator on screen?
#
# While Claude works it prints a status line carrying an elapsed timer and a
# token counter — "✻ Pontificating… (1m 19s · ↓ 3.8k tokens)". The verb and
# the spinner glyph both rotate, and past a minute the timer switches from
# "45s" to "1m 19s", so neither is safe to match on. The stable part is the
# parenthesised "(<timer> · <arrow> <n> tokens)" tail, which only ever
# appears while a turn is in flight.
#
# Deliberately NOT keyed on "esc to interrupt": current Claude shows that
# hint only intermittently, and it matches this very source file whenever a
# transcript quoting it is on screen (a false positive we hit in testing).
#
# The line sits a few rows above the prompt box, so look wider than the 8
# lines capture_pane_signature keeps — but only above the box (see
# _pane_regions). Isolated for stubbing, like its sibling above:
# capture-pane needs a live tmux server, absent under bats.
#
# Also working: a background agent still in flight. Main then sits idle at
# the prompt with no counter at all, and the agent can go minutes without
# writing a file (one waiting on its own background shell wrote nothing for
# 30 minutes), so neither the counter nor the mtime fallback sees it. The
# agent list under the prompt does (#114). So does a background shell
# (run_in_background), counted on the mode line (#133).
#
# $2 (optional): the pane text. Omitted, the pane is captured; passed, even
# as "", it is used as is.
pane_shows_working() {
    local text
    if [[ -n "${2+set}" ]]; then
        text="$2"
    else
        if tower_snapshot_pane "$1"; then
            text="$TOWER_PANE_TEXT"
        else
            text=$(session_tmux capture-pane -t "${1}:^" -p 2>/dev/null) || return 1
        fi
    fi
    _pane_scan "$text"
    ((PANE_WORKING || PANE_AGENTS > 0 || PANE_SHELLS > 0))
}

# Number of background agents the pane lists as running. $2 as above.
pane_agent_count() {
    local text
    if [[ -n "${2+set}" ]]; then
        text="$2"
    else
        if tower_snapshot_pane "$1"; then
            text="$TOWER_PANE_TEXT"
        elif ! text=$(session_tmux capture-pane -t "${1}:^" -p 2>/dev/null); then
            echo 0
            return 0
        fi
    fi
    _pane_scan "$text"
    echo "$PANE_AGENTS"
}

# Read a pane capture around its prompt box.
#
#   ... transcript, then main's "(1m 19s · ↓ 3.8k tokens)" counter ...
#   ────────────────                     <- box top
#   ❯ <prompt>
#   ────────────────                     <- box bottom: the last pure rule
#     <status line>
#     ⏵⏵ auto mode on · 1 shell
#     ● main                             <- agent list, one row per agent
#     ◯ tower-reviewer  Writing m.sh   5m 1s · ↓ 69.6k tokens
#
# Sets PANE_WORKING (1 when main's counter is among the last 12 non-empty
# lines above the box), PANE_AGENTS (agent rows below it) and PANE_SHELLS
# (the "· N shell(s)" count on the mode line below it: background shells
# started with run_in_background, which leave the count as they finish). The split
# matters both ways. The agent list grows a row per agent and, read as "the
# last 12 lines", pushed main's counter out of view (#88). And an agent row
# means a live agent only where Claude draws the list: not in transcript
# text above, and only while it is the pane's bottom line. The tmux session
# is a shell that outlives Claude, last frame and all, and a shell prompt
# under a dead list is not work. With no rule on screen (a dialog, a stub)
# the whole capture is "above": the reading before #114. The shell count is
# believed on the same terms as agent rows: only when nothing but the agent
# list follows its line, so a dead Claude's last frame under a shell prompt
# counts no shells.
#
# Pure bash, no forks: this runs for every live row of every rebuild. And
# no quantifier or bracket set over a multi-byte character, because =~
# follows the locale; under C, "─+" repeats only the last byte of "─".
# Sets globals; call it bare, never under $(...).
_pane_scan() {
    # C locale for speed; the patterns below are written to mean the same
    # under it (see above).
    local LC_ALL=C
    local line i last=-1 top=-1 from
    local -a lines=()
    local counter_re='\(([0-9]+m )?[0-9]+s · .*tokens\)'
    local agent_re='^ +(◯|●|○|◉|◎) +[^ ].* ([0-9]+m )?[0-9]+s · .*tokens *$'
    local list_re='^ +(◯|●|○|◉|◎) +[^ ]'
    local shell_re='· ([0-9]+) shells?( ·| *$)'
    PANE_WORKING=0 PANE_AGENTS=0 PANE_SHELLS=0
    # Split, not a read loop: see tower_split_nonblank.
    tower_split_nonblank "$1"
    lines=("${TOWER_LINES[@]+"${TOWER_LINES[@]}"}")
    for i in "${!lines[@]}"; do
        # The prefix test first: the substitution is slow, and almost no
        # line starts with a rule.
        if [[ "${lines[i]}" == ─* && -z "${lines[i]//─/}" ]]; then
            top=$last
            last=$i
        fi
    done
    if ((last < 0)); then
        top=${#lines[@]}
    elif ((top < 0)); then
        top=$last
    fi

    from=$((top - 12))
    ((from < 0)) && from=0
    for ((i = from; i < top; i++)); do
        if [[ "${lines[i]}" =~ $counter_re ]]; then
            PANE_WORKING=1
            break
        fi
    done

    ((last >= 0)) || return 0
    local shells=0
    for ((i = last + 1; i < ${#lines[@]}; i++)); do
        if ((shells == 0)) && [[ "${lines[i]}" =~ $shell_re ]]; then
            shells=${BASH_REMATCH[1]}
        elif ((shells > 0)) && ! [[ "${lines[i]}" =~ $list_re ]]; then
            shells=0
            break
        fi
    done
    PANE_SHELLS=$shells

    [[ "${lines[${#lines[@]} - 1]}" =~ $agent_re ]] || return 0
    for ((i = last + 1; i < ${#lines[@]}; i++)); do
        [[ "${lines[i]}" =~ $agent_re ]] && PANE_AGENTS=$((PANE_AGENTS + 1))
    done
    return 0
}

# Background agents the transcript shows as launched and not yet stopped.
#
# The agent list under the prompt cannot say this on its own: Claude keeps
# a finished agent's row there, timer frozen and drawn exactly like a
# running one (◯), until the user clears it. One stayed 18 hours (#123).
# The parent transcript records each start and stop with the agent's id:
#
#   start - the Agent tool's result on launch ("status":"async_launched",
#           "agentId":"<id>"), or SendMessage reviving a stopped agent
#           ("resumedAgentId":"<id>")
#   stop  - a <task-notification> carrying <task-id><id></task-id>, whatever
#           the status (completed, failed, killed, stopped)
#
# The last event per id wins. Background shells notify the same way under
# ids never started as agents, so a stop only counts for a known id.
#
# Known gap: a message queued to an agent that then finishes revives it
# without any start record; that agent reads as stopped — the reading
# before #114, not a false busy.
#
# A long-running agent's launch can be far back, and grepping a 900MB
# transcript takes over a second, on every rebuild for as long as a stale
# row stays on screen. So the state is cached per transcript with the size
# read so far, and a later call reads only what was appended. It re-reads a
# little before that point, so a record cut by a write in progress is seen
# whole next time. Replaying events in order cannot change the result: the
# replayed stretch ends with each id's latest event. A file shorter than
# the cached size has been rewritten and is read from the start.
transcript_running_agents() {
    local jsonl="$1" rec id n=0 size from=0 cached=""
    local -A state=()
    local start_re='"(agentId|resumedAgentId)":"([0-9a-z]+)"'
    local stop_re='<task-id>([0-9a-z]+)</task-id>'
    local cache="${TOWER_NAV_STATE_DIR}/agents/${jsonl##*/}"

    size=$(stat -c %s -- "$jsonl" 2>/dev/null) || {
        echo 0
        return 0
    }
    if [[ -f "$cache" ]]; then
        {
            IFS=$'\t' read -r cached rec
            if [[ "$rec" == "$jsonl" && "$cached" =~ ^[0-9]+$ ]] && ((cached <= size)); then
                while read -r id rec; do
                    [[ -n "$id" ]] && state[$id]=$rec
                done
            else
                cached=""
            fi
        } <"$cache"
    fi

    if [[ "$cached" != "$size" ]]; then
        [[ -n "$cached" ]] && from=$((cached > 4096 ? cached - 4096 : 0))
        while IFS= read -r rec; do
            if [[ "$rec" =~ $start_re ]]; then
                state[${BASH_REMATCH[2]}]=1
            elif [[ "$rec" =~ $stop_re ]]; then
                id=${BASH_REMATCH[1]}
                [[ -n "${state[$id]-}" ]] && state[$id]=0
            fi
        done < <(tail -c "+$((from + 1))" -- "$jsonl" 2>/dev/null |
            LC_ALL=C grep -aoE \
                '"status":"async_launched","agentId":"[0-9a-z]+"|"resumedAgentId":"[0-9a-z]+"|<task-id>[0-9a-z]+</task-id>')
        if mkdir -p "${cache%/*}" 2>/dev/null; then
            {
                printf '%s\t%s\n' "$size" "$jsonl"
                for id in "${!state[@]}"; do
                    printf '%s %s\n' "$id" "${state[$id]}"
                done
            } >"${cache}.$$" 2>/dev/null && mv -f "${cache}.$$" "$cache" 2>/dev/null
        fi
    fi

    for id in "${!state[@]}"; do
        ((state[$id])) && n=$((n + 1))
    done
    echo "$n"
}

# Is the session working?
#
# Two independent signals, because each is blind on its own:
#
#   pane   - authoritative while a turn runs, but needs a live tmux pane.
#   mtime  - works for unmanaged/dormant rows, but only sees COMPLETED
#            messages. Claude writes the transcript when a message lands,
#            so a long tool call, a slow turn, or a thinking subagent
#            writes nothing at all and the mtime ages out mid-work. Measured
#            on this machine: 91 mid-work silences over 45s, worst 650s —
#            i.e. ~11 minutes of real work reading as idle.
#
# So the pane decides whenever it can be read, and the mtime only when
# it cannot (no session id, or capture-pane failed). Raising
# TOWER_BUSY_WINDOW would only trade this false-idle for a longer
# false-busy at session start (see the window's own note above).
#
# $2 (optional): tmux session whose pane to read.
# $3 (optional): pre-fetched pane text, for callers that already captured
# it or tests that cannot reach a tmux server.
#
# Forward $3 only when it was given. Passing "${3-}" unconditionally hands
# pane_shows_working an empty string it takes as the pane, so production
# never captured a pane at all and busy was mtime alone (#114).
is_session_busy() {
    local jsonl="$1"
    local session_id="${2-}"
    local activity now

    # A readable pane decides on its own. Claude keeps appending to the
    # transcript after a turn ends (stop_hook_summary, turn_duration, and
    # an away_summary minutes later), and each append used to keep an idle
    # session spinning for TOWER_BUSY_WINDOW (#88). The mtime is only for
    # a pane that cannot be read.
    local text
    if [[ -n "$session_id" ]]; then
        if [[ -n "${3+set}" ]]; then
            text="$3"
        elif tower_snapshot_pane "$session_id"; then
            text="$TOWER_PANE_TEXT"
        elif ! text=$(session_tmux capture-pane -t "${session_id}:^" -p 2>/dev/null); then
            session_id=""
        fi
    fi
    if [[ -n "$session_id" ]]; then
        # Bare call, not under $(...): the PANE_* globals it sets are read
        # right below.
        pane_shows_working "$session_id" "$text" || return 1
        ((PANE_WORKING)) && return 0
        # A background shell is work too (#133): a dev server keeps the row
        # spinning for as long as it runs, and the ⚙N badge says why.
        ((PANE_SHELLS > 0)) && return 0
        # Agent rows alone: Claude keeps a finished agent's row on screen,
        # so believe them only while the transcript has one in flight.
        (($(transcript_running_agents "$jsonl") > 0))
        return
    fi

    activity=$(get_session_activity "$jsonl")
    now=$(date +%s)
    ((now - activity <= TOWER_BUSY_WINDOW))
}

# How long a transcript-less session may still claim to be starting up.
# Generous: Claude can take a while to write its first line on a cold start,
# and the cost of being wrong is only that a placeholder row lingers.
readonly TOWER_STARTING_WINDOW="${TOWER_STARTING_WINDOW:-120}"

# Was this session registered within the starting window?
# An unreadable or absent created_at counts as fresh: a session with no usable
# timestamp is far more likely to be one just created than a stale one, and
# showing a placeholder briefly beats mislabelling a genuinely new session.
_session_is_fresh() {
    local session_id="$1" created epoch now
    # `local` on the META_* names first: load_metadata assigns them
    # unconditionally, and without this a read here would overwrite whatever
    # the caller had loaded for a different session.
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR=""
    load_metadata "$session_id" 2>/dev/null || return 0
    created="$META_CREATED_AT"
    [[ -n "$created" ]] || return 0
    epoch=$(date -d "$created" +%s 2>/dev/null) || return 0
    [[ -n "$epoch" ]] || return 0
    now=$(date +%s)
    ((now - epoch <= TOWER_STARTING_WINDOW))
}

# Display state for the Navigator list.
#   starting - tmux session exists but Claude has written no transcript yet
#   busy    - tmux session exists, activity within window
#   active  - tmux session exists
#   dormant - registered, resumable (jsonl + cwd exist)
#   dead    - registered but cwd dir is gone -> --resume can never find it
#   lost    - registered but transcript gone (Claude's ~30-day cleanup)
#   ""      - not registered, no tmux
get_display_state() {
    local session_id="$1"
    local claude_id="${session_id#tower_}"
    local jsonl

    if tower_session_live "$session_id"; then
        # Follow the session the pane is really running (see live_claude_id).
        # Through the build's memo (lib/list-snapshot.sh): no fork in a build.
        _memo_cid "$session_id"
        claude_id="$MEMO_CID"
        local found=0
        _memo_jsonl "$claude_id" && found=1
        jsonl="$MEMO_JSONL"
        if ((!found)) && _session_is_fresh "$session_id"; then
            # A tmux session with no transcript behind it is one Claude has
            # only just been launched into. Distinguishing this from "active"
            # is what lets the list show it as a placeholder instead of a
            # fully-fledged row whose directory it cannot yet name.
            #
            # Only while it is actually new, though. The same shape holds for
            # a long-lived session whose transcript Claude has since garbage
            # collected, and for one where claude never launched at all (the
            # tmux shell outlives a crash). Left unbounded, both would read
            # "starting…" forever — worse than the "active" this replaced.
            echo "starting"
        elif [[ -z "${jsonl:-}" ]]; then
            echo "active"
        elif is_session_busy "$jsonl" "$session_id"; then
            echo "busy"
        else
            echo "active"
        fi
        return 0
    fi

    has_metadata "$session_id" || return 0

    # No pane: follow the id last seen live there, if any (live_id= in the
    # metadata), so a /clear'd session does not snap back to its launch id.
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"
    if ! _memo_jsonl "$claude_id"; then
        echo "lost"
        return 0
    fi
    jsonl="$MEMO_JSONL"

    local cwd
    _memo_cwd "$jsonl" || true
    cwd="$MEMO_CWD"
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        echo "dead"
    elif is_claude_process_alive "$claude_id"; then
        # Running outside Tower's tmux (fork/plain terminal). Resuming
        # would open a second copy of a live session.
        echo "external"
    else
        echo "dormant"
    fi
}

# Candidate sessions for the add flow.
# Output: <sessionId>\t<mtime_epoch>\t<cwd>   newest first
# Excludes: registered, empty shells, tmp-internal, missing-cwd sessions.
list_addable_sessions() {
    local f session_id cwd mtime
    for f in "$CLAUDE_PROJECTS_DIR"/*/*.jsonl; do
        [[ -f "$f" ]] || continue
        session_id="${f##*/}"
        session_id="${session_id%.jsonl}"
        [[ "$session_id" =~ ^[0-9a-f-]{36}$ ]] || continue
        has_metadata "tower_${session_id}" && continue
        session_has_messages "$f" || continue
        cwd=$(get_session_cwd "$f") || continue
        [[ -n "$cwd" && -d "$cwd" ]] || continue
        case "$cwd" in
            "${TMPDIR:-/tmp}"/*) continue ;;
        esac
        mtime=$(stat -c %Y -- "$f" 2>/dev/null) || continue
        printf '%s\t%s\t%s\n' "$session_id" "$mtime" "$cwd"
    done | sort -t "$(printf '\t')" -k2,2nr
}

# The session id a pid is really running.
#
# The .json records the id claude launched with, which goes stale the moment
# the process resumes a different session: `claude --resume <id>` keeps
# writing the ORIGINAL sessionId while actually running <id>. argv is the
# only place the truth survives, so it wins when it disagrees. Falls back to
# the recorded id when argv is unreadable (a foreign-owned /proc entry) or
# carries no --resume.
_live_session_id() {
    _set_live_session_id "$1" "$2"
    echo "$LIVE_SESSION_ID"
}

# Same, into LIVE_SESSION_ID, with no fork: the process table asks this once
# per live claude, and a $(...) per process made `r` and every list build
# wait seconds on a machine with forty of them (#138). The id after the last
# --resume wins, as it does on claude's own command line.
LIVE_SESSION_ID=""
_set_live_session_id() {
    local pid="$1" i rid="" a
    local -a argv=()
    LIVE_SESSION_ID="$2"
    [[ -r "/proc/${pid}/cmdline" ]] || return 0
    # read -d '' rather than mapfile -d, which needs bash 4.4.
    while IFS= read -r -d '' a; do
        argv+=("$a")
    done 2>/dev/null <"/proc/${pid}/cmdline" || true
    local fork="" sid=""
    for ((i = 0; i + 1 < ${#argv[@]}; i++)); do
        case "${argv[$i]}" in
            --resume) rid="${argv[$((i + 1))]}" ;;
            --session-id) sid="${argv[$((i + 1))]}" ;;
        esac
    done
    for a in "${argv[@]}"; do [[ "$a" == --fork-session ]] && fork=1; done
    # A copy (--resume SRC --fork-session --session-id NEW) runs NEW; read
    # as SRC it made a dormant SRC look running elsewhere (#176).
    [[ -n "$fork" && -n "$sid" ]] && rid="$sid"
    [[ "$rid" =~ ^[0-9a-fA-F-]{36}$ ]] && LIVE_SESSION_ID="$rid"
    return 0
}

# ----------------------------------------------------------------------------
# Which session is a Tower pane really running?
#
# A row is keyed by the id the session was launched with (tower_<id>), but
# Claude can switch session inside the pane — /clear starts a new id — and
# from then on the launch id's transcript stops moving. Keyed on it, the row
# froze on the old title and state, and the live process was counted as an
# unmanaged ⚡ stray in its own group (#43). The pane's tty is the link: the
# claude process whose tty is the pane's tty is the session on screen.
#
# The map is built ONCE per list build, in the calling shell, with one
# list-panes and one ps for all live pids. Everything else only reads it —
# and a read is safe from inside $(...), where a cache write would be thrown
# away with the subshell. The live id is also written to the session's
# metadata (live_id=), so once the pane is gone the row, the unread mark and
# `r` keep following the session the user was actually in, not the one they
# launched a week ago.
#
# LIVE_ID_MAP lines: "<tower_id>\t<live claude id>". TOWER_PANE_TTYS lines:
# "/dev/pts/N" for every pane on the session server. LIVE_PROCS_TABLE is the
# build's list_live_claude_processes output, read by is_claude_process_alive
# once LIVE_PROCS_READY is set.
# ----------------------------------------------------------------------------
LIVE_ID_MAP=""
LIVE_ID_SHARED=""
TOWER_PANE_TTYS=""
LIVE_PROCS_TABLE=""
LIVE_PROCS_READY=""

# The sessionId Claude itself records for a pid, straight from its
# ~/.claude/sessions/<pid>.json — bash-only, no fork. This is the value that
# moves on /clear; argv keeps saying --resume <old>.
_json_session_id() {
    _json_session_id_set "$1" || return 1
    printf '%s\n' "$JSON_SESSION_ID"
}

# The same into JSON_SESSION_ID. Call it bare: the list build asks it once
# per pane, and $(...) was a fork apiece (#226).
_json_session_id_set() {
    JSON_SESSION_ID=""
    local f="$CLAUDE_LIVE_SESSIONS_DIR/$1.json" line sid
    [[ -r "$f" ]] || return 1
    IFS= read -r line <"$f" || [[ -n "$line" ]] || return 1
    [[ "$line" == *'"sessionId":"'* ]] || return 1
    sid="${line#*\"sessionId\":\"}"
    sid="${sid%%\"*}"
    [[ -n "$sid" ]] || return 1
    JSON_SESSION_ID="$sid"
}

# Build LIVE_ID_MAP and TOWER_PANE_TTYS for this build, and persist any live
# id that differs from the registered one. Call it bare (not under $(...)).
build_live_id_map() {
    LIVE_ID_MAP=""
    LIVE_ID_SHARED=""
    TOWER_PANE_TTYS=""
    # Taken before the pane check: paneless (dormant/external) rows are the
    # ones that ask is_claude_process_alive.
    local table
    table=$(list_live_claude_processes)
    LIVE_PROCS_TABLE="$table"
    LIVE_PROCS_READY=1

    local panes
    panes=$(session_tmux list-panes -a -F '#{session_name}'$'\t''#{pane_tty}' 2>/dev/null) || panes=""
    [[ -n "$panes" ]] || return 0
    TOWER_PANE_TTYS=$(cut -f2 <<<"$panes")

    # tty of every live claude pid, one ps for all of them.
    local pids="" sid pid _cwd ptys
    while IFS=$'\t' read -r sid pid _cwd; do
        [[ -n "$pid" ]] && pids+="${pids:+,}$pid"
    done <<<"$table"
    [[ -n "$pids" ]] || return 0
    ptys=$(ps -o pid=,tty= -p "$pids" 2>/dev/null || true)

    # The claude pids on each tty, in ps's order, so a pane looks up its own
    # tty instead of walking every ps row (#226: 55 panes x 76 rows).
    local session tty ppid ptty live registered from_json
    local -A tty_pids=()
    while read -r ppid ptty; do
        [[ -n "$ppid" && -n "$ptty" && "$ptty" != "?" ]] || continue
        tty_pids["/dev/$ptty"]+="${tty_pids["/dev/$ptty"]:+ }$ppid"
    done <<<"$ptys"
    while IFS=$'\t' read -r session tty; do
        [[ "$session" == tower_* && -n "$tty" ]] || continue
        [[ -n "${tty_pids["$tty"]:-}" ]] || continue
        for ppid in ${tty_pids["$tty"]}; do
            from_json=1
            if _json_session_id_set "$ppid"; then
                live="$JSON_SESSION_ID"
            else
                from_json=""
                live=$(awk -F'\t' -v p="$ppid" '$2==p{print $1; exit}' <<<"$table")
            fi
            [[ -n "$live" ]] || continue
            LIVE_ID_MAP+="${session}"$'\t'"${live}"$'\n'
            registered="${session#tower_}"
            # Only Claude's own record is persisted. The fallback is argv's
            # --resume id, stale after a /clear; good enough for this build's
            # display, wrong to resume from later (#176).
            if [[ -n "$from_json" && "$live" != "$registered" ]]; then
                record_live_id "$session" "$live" "pid $ppid, $tty"
            fi
            break
        done
    done <<<"$panes"
    # Sessions whose panes run one conversation between them (#176), one
    # awk per build so a row asks without forking.
    if [[ -n "$LIVE_ID_MAP" ]]; then
        LIVE_ID_SHARED=$(awk -F'\t' 'NF == 2 { n[$2]++; s[NR] = $1; l[NR] = $2 }
            END { for (i in s) if (n[l[i]] > 1) print s[i] }' <<<"$LIVE_ID_MAP")
    fi
    return 0
}

# Does Tower session $1's pane run a conversation another pane runs too?
# No fork: the Navigator asks once per row.
is_conversation_shared() {
    [[ -n "$LIVE_ID_SHARED" && $'\n'"$LIVE_ID_SHARED"$'\n' == *$'\n'"$1"$'\n'* ]]
}

# The pid of a claude process running conversation $1, if any. Claude's own
# record wins over argv: after a /clear argv still names the old one.
conversation_running_pid() {
    local want="$1" sid pid _cwd js
    while IFS=$'\t' read -r sid pid _cwd; do
        [[ -n "$pid" ]] || continue
        js=$(_json_session_id "$pid") || js="$sid"
        if [[ "$js" == "$want" ]]; then
            printf '%s\n' "$pid"
            return 0
        fi
    done < <(list_live_claude_processes)
    return 0
}

# The other running Tower session whose pane runs the same conversation as
# $1's, from this build's LIVE_ID_MAP. Empty when none. Two panes on one
# conversation write one transcript (#176); the list marks both rows.
shared_conversation_with() {
    local session_id="$1" mine line
    is_conversation_shared "$session_id" || return 0
    line=$'\n'"$LIVE_ID_MAP"
    [[ "$line" == *$'\n'"${session_id}"$'\t'* ]] || return 0
    mine="${line#*$'\n'"${session_id}"$'\t'}"
    mine="${mine%%$'\n'*}"
    awk -F'\t' -v id="$mine" -v me="$session_id" '$2==id && $1!=me{print $1; exit}' <<<"$LIVE_ID_MAP"
}

# The Claude session id Tower session $1 (tower_<id>) really refers to: the
# one on its pane now, else the one last recorded there, else the launch id.
live_claude_id() {
    local session_id="$1" line key map
    # C locale: the match below is over the whole map, and bash walks bytes
    # far faster than UTF-8 characters.
    local LC_ALL=C
    if [[ -n "$LIVE_ID_MAP" ]]; then
        # String matching, not grep: every per-row lookup in a build asks
        # this, several times a row.
        key=$'\n'"${session_id}"$'\t'
        map=$'\n'"$LIVE_ID_MAP"
        if [[ "$map" == *"$key"* ]]; then
            # %% and an offset, not ${map#*"$key"}: a leading * makes bash
            # try every start against every end, 17 ms on a 5 KB map.
            line="${map%%"$key"*}"
            line="${map:${#line}+${#key}}"
            line="${line%%$'\n'*}"
            if [[ -n "$line" ]]; then
                printf '%s\n' "$line"
                return 0
            fi
        fi
    fi
    local META_SESSION_NAME="" META_CREATED_AT="" META_LAUNCH_DIR="" META_LIVE_ID=""
    if load_metadata "$session_id" 2>/dev/null && [[ -n "$META_LIVE_ID" ]]; then
        printf '%s\n' "$META_LIVE_ID"
        return 0
    fi
    printf '%s\n' "${session_id#tower_}"
}

# Is pid $1 running inside a Tower pane? (Reads the build's pane tty list;
# without a build, one list-panes.)
_pid_in_tower_pane() {
    local ptty ttys="$TOWER_PANE_TTYS"
    [[ -n "$ttys" ]] || ttys=$(session_tmux list-panes -a -F '#{pane_tty}' 2>/dev/null || true)
    [[ -n "$ttys" ]] || return 1
    ptty=$(ps -o tty= -p "$1" 2>/dev/null | tr -d ' ')
    [[ -n "$ptty" && "$ptty" != "?" ]] || return 1
    grep -qxF -- "/dev/$ptty" <<<"$ttys"
}

# Live claude processes, from Claude's own per-process files
# (~/.claude/sessions/<pid>.json, written by every running claude).
# Output: <sessionId>\t<pid>\t<cwd>   one line per process that is alive.
#
# Only real sessions are listed. `"kind":"bg"` covers the daemon helpers
# (`claude bg-spare`, bg-pty-host) — they carry a sessionId and cwd like any
# session, but they are infrastructure: nothing a user can attach to or would
# recognise as work in their project.
#
# Builtins only, no fork per file: read, [[ =~ ]] and _set_live_session_id.
# The forking version took two seconds for forty live processes, and `r`
# waited on it before every start (#138).
list_live_claude_processes() {
    local f pid line sid cwd
    local re_kind='"kind":"([^"]*)"' re_sid='"sessionId":"([^"]*)"' re_cwd='"cwd":"([^"]*)"'
    for f in "$CLAUDE_LIVE_SESSIONS_DIR"/*.json; do
        [[ -f "$f" ]] || continue
        pid="${f##*/}"
        pid="${pid%.json}"
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        kill -0 "$pid" 2>/dev/null || continue
        line=""
        # read returns 1 at end of file, which is the usual case here.
        IFS= read -r -d '' -n 2000 line 2>/dev/null <"$f" || true
        [[ "$line" =~ $re_kind && "${BASH_REMATCH[1]}" == bg ]] && continue
        [[ "$line" =~ $re_sid ]] || continue
        sid="${BASH_REMATCH[1]}"
        cwd=""
        [[ "$line" =~ $re_cwd ]] && cwd="${BASH_REMATCH[1]}"
        _set_live_session_id "$pid" "$sid"
        printf '%s\t%s\t%s\n' "$LIVE_SESSION_ID" "$pid" "$cwd"
    done
    return 0
}

# Is a live claude process running this session id (without tower_ prefix)?
# Reads the build's table when there is one: a rescan costs a kill -0 and a
# ps per live process, and the list and the queue ask once per paneless row.
is_claude_process_alive() {
    local session_id="$1" table
    if [[ -n "$LIVE_PROCS_READY" ]]; then
        table="$LIVE_PROCS_TABLE"
    else
        table=$(list_live_claude_processes)
    fi
    [[ $'\n'"$table" == *$'\n'"${session_id}"$'\t'* ]]
}

# --- Wait-queue detection --------------------------------------------------
# A session is "waiting" when Claude has stopped and needs the user. The
# status field in ~/.claude/sessions/<pid>.json cannot tell a permission
# prompt from a finished session (both read "idle") — the distinguishing
# signal is on screen, so managed sessions are classified by their pane.

# Last lines of a Tower-managed session's pane. Isolated so tests can stub
# it (capture-pane needs a live tmux server). Empty when uncapturable.
capture_pane_signature() {
    local session_id="$1" text
    if tower_snapshot_pane "$session_id"; then
        text="$TOWER_PANE_TEXT"
    else
        text=$(session_tmux capture-pane -t "${session_id}:^" -p 2>/dev/null) || text=""
    fi
    tower_nonblank_lines "$text"
    [[ -n "$TOWER_NONBLANK" ]] && printf '%s\n' "$TOWER_NONBLANK"
    return 0
}

# Classify a pane's text into a wait kind, or empty if the pane shows work
# in progress. Pass the whole screen: a prompt whose choices wrap can push
# its "❯ 1." cursor far above the last few lines. Signatures verified
# against live Claude panes (tests/fixtures/panes).
#   working (esc to interrupt)            -> "" (not waiting)
#   a choice to pick + "Do you want" etc. -> permission
#   a choice to pick ("❯ 1." or [y/N])    -> question
#   otherwise                             -> input (finished, awaiting a prompt)
# Choices count only below the last full rule (─). At rest Claude draws its
# input box between two rules, so below them sits only the status line;
# Claude's reply, the user's messages and a draft in the box are above. A
# prompt replaces the input box and lists its choices under its own top
# rule. Reading the whole bottom of the screen, a reply that merely asked
# "do you want …?" passed for a permission prompt and tower send refused to
# answer it (#195). With no rule on screen, the last 8 lines stand in.
#
# Pure bash: it runs twice for every live row of every list build (the wait
# state and the attention), and the grep/tail/awk it used to start were a
# third of a build's processes (#97). Case-insensitive like the grep -i it
# replaced, through nocasematch, which is put back before returning.
classify_pane_wait() {
    _classify_pane_wait_set "$1"
    printf '%s\n' "$PANE_WAIT_KIND"
}

# The same answer into PANE_WAIT_KIND, without a subshell. Call it bare.
PANE_WAIT_KIND=""
_classify_pane_wait_set() {
    local restore=""
    shopt -q nocasematch || restore=1
    shopt -s nocasematch
    _classify_pane_wait_ci "$1"
    [[ -n "$restore" ]] && shopt -u nocasematch
    return 0
}

_classify_pane_wait_ci() {
    # C locale: matching is several times faster on bytes, and every pattern
    # here is ASCII apart from literal characters (❯, ─), which match as
    # byte sequences all the same. nocasematch folds ASCII, as grep -i did.
    local LC_ALL=C
    local text="$1" line last="" below="" i n rule=-1
    local -a lines=()
    if [[ "$text" == *$'\n\n'* || "$text" == $'\n'* ]]; then
        # Blank lines count toward the last 8 (tail -n 8 did). Every caller
        # in Tower passes the screen without them, so this read is rare.
        while IFS= read -r line; do
            lines+=("$line")
        done <<<"$text"
    else
        tower_split_nonblank "$text"
        lines=("${TOWER_LINES[@]+"${TOWER_LINES[@]}"}")
        # An empty screen is one empty line, as the here-string read it.
        ((${#lines[@]})) || lines=("")
    fi
    n=${#lines[@]}
    # The last 8 lines.
    for ((i = n > 8 ? n - 8 : 0; i < n; i++)); do
        last+="${lines[i]}"$'\n'
    done
    PANE_WAIT_KIND=""
    if [[ "$last" == *"esc to interrupt"* || "$last" == *"to interrupt)"* ]]; then
        return 0
    fi
    # The folder-trust dialog (#194) has no numbers and its cursor starts
    # on "No, exit", so the choice test below does not see it. Its own
    # matcher wants whole choice lines and its footer at the bottom, so a
    # reply quoting the dialog is not taken for it. The account dialog a
    # profile switch meets (#264) looks the same and waits the same.
    if pane_shows_trust_dialog "$text" || pane_shows_account_dialog "$text"; then
        PANE_WAIT_KIND=permission
        return 0
    fi
    for ((i = 0; i < n; i++)); do
        [[ "${lines[i]}" == "────────"* ]] && rule=$i
    done
    if ((rule >= 0)); then
        # Every line after the last rule.
        for ((i = rule + 1; i < n; i++)); do
            below+="${lines[i]}"$'\n'
        done
    else
        below=$last
    fi
    local choice_re='❯ ?[0-9]+\.|\[y/n\]'
    local perm_re='\[y/n\]|do you want|yes, and|no, and (tell|keep)|proceed\?'
    if ! [[ "$below" =~ $choice_re ]]; then
        PANE_WAIT_KIND=input
    elif [[ "$below" =~ $perm_re ]]; then
        PANE_WAIT_KIND=permission
    else
        PANE_WAIT_KIND=question
    fi
    return 0
}

# Wait kind for a session, or empty when it is not waiting on the user.
#   busy / working              -> "" (skip)
#   managed + idle              -> classify by pane
#   external (live, no pane)    -> coarse "input" (can't see the prompt)
#   dead/lost (registered)      -> error
#   dormant                     -> "" (not waiting)
# $2 (optional): pre-fetched pane text, so a caller that already captured
# the pane (or a test) can pass it instead of shelling out again.
get_wait_state() {
    _wait_state_set "$@"
    printf '%s\n' "$WAIT_KIND"
}

# The same answer into WAIT_KIND, without a subshell: the list asks it of
# every row. Call it bare.
WAIT_KIND=""
_wait_state_set() {
    WAIT_KIND=""
    local session_id="$1"
    local pane="${2-}"
    local claude_id
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"
    local jsonl

    if tower_session_live "$session_id"; then
        # Managed: a real pane exists. Working sessions are not waiting,
        # except one busy only for its background shells (#133): Claude sits
        # at its prompt while a dev server runs, and that is waiting on you.
        # Bare call, so the PANE_* it leaves are readable; zeroed first so the
        # mtime fallback (pane unreadable) cannot leave a stale shell count.
        PANE_WORKING=0 PANE_AGENTS=0 PANE_SHELLS=0
        if _memo_jsonl "$claude_id" && jsonl="$MEMO_JSONL" && is_session_busy "$jsonl" "$session_id" &&
            ! ((PANE_SHELLS > 0 && !PANE_WORKING && PANE_AGENTS == 0)); then
            return 0
        fi
        if [[ -z "${2+set}" ]]; then
            if tower_snapshot_pane "$session_id"; then
                tower_nonblank_lines "$TOWER_PANE_TEXT"
                pane="$TOWER_NONBLANK"
            else
                pane=$(capture_pane_signature "$session_id")
            fi
        fi
        _classify_pane_wait_set "$pane"
        WAIT_KIND="$PANE_WAIT_KIND"
        return 0
    fi

    has_metadata "$session_id" || return 0

    if ! _memo_jsonl "$claude_id"; then
        WAIT_KIND=error   # lost: transcript gone
        return 0
    fi
    jsonl="$MEMO_JSONL"
    local cwd
    _memo_cwd "$jsonl" || true
    cwd="$MEMO_CWD"
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        WAIT_KIND=error   # dead: cwd gone
        return 0
    fi
    if is_claude_process_alive "$claude_id"; then
        WAIT_KIND=input   # external live process — coarse, pane unreachable
        return 0
    fi
    return 0          # dormant: registered, not running, not waiting
}

# Epoch when the wait began ≈ when work last stopped (newest activity).
# Returns 0 when unknown, so an unknown wait sorts as oldest (surfaced).
wait_since() {
    local session_id="$1"
    local claude_id
    claude_id=$(live_claude_id "$session_id")
    local jsonl
    jsonl=$(find_session_jsonl "$claude_id" 2>/dev/null) || { echo 0; return 0; }
    get_session_activity "$jsonl"
}

# Count of live claude processes in a directory whose session is NOT
# registered in Tower — forks/sessions started outside Tower's tmux.
#
# $2 (optional): a pre-fetched live-process table (the output of
# list_live_claude_processes). Scanning the live-process table means walking
# ~/.claude/sessions, one kill -0 + grep per entry — a full rescan per call.
# build_session_list calls this once per project dir, so without the snapshot
# it rescans the same table N times per refresh. Pass the table in to scan the
# processes once and reuse it. Falls back to a fresh scan when omitted.
count_unregistered_processes_in_dir() {
    local dir="$1"
    local table="${2-}"
    local sid _pid cwd n=0
    local -a counted=()
    local seen s
    # Identity of the session hosting Tower. claude exports both; the pid is
    # the unambiguous key (a session id can span several pids), the id is the
    # fallback when the navigator runs one process removed from claude.
    local self_pid="${CLAUDE_PID:-}" self_sid="${CLAUDE_CODE_SESSION_ID:-}"
    if [[ -z "${2+set}" ]]; then
        table=$(list_live_claude_processes)
    fi
    while IFS=$'\t' read -r sid _pid cwd; do
        [[ -z "$sid" ]] && continue
        [[ "$cwd" == "$dir" ]] || continue
        has_metadata "tower_${sid}" && continue
        # The session hosting Tower itself is not an unnoticed stray — it is
        # the user, right here. Counting it would put a ⚡ on every project
        # dir the user actually works in, which is where the mark is least
        # informative and most alarming.
        [[ -n "$self_pid" && "$_pid" == "$self_pid" ]] && continue
        [[ -n "$self_sid" && "$sid" == "$self_sid" ]] && continue
        # A claude inside a Tower pane is managed even when its session id
        # is not the one Tower launched (it switched session in place).
        _pid_in_tower_pane "$_pid" && continue
        # One session can hold several live pids, in several dirs (a resumed
        # session leaves its old process running). The mark counts SESSIONS
        # you cannot see, so each id contributes at most one.
        seen=0
        for s in "${counted[@]:-}"; do
            [[ "$s" == "$sid" ]] && seen=1 && break
        done
        ((seen)) && continue
        counted+=("$sid")
        n=$((n + 1))
    done <<<"$table"
    echo "$n"
}

# Count of a session's active subagents: transcripts touched within
# TOWER_BUSY_WINDOW, or the agent list in its pane, whichever is larger.
# The list sees a background agent that writes nothing while it waits; the
# transcripts see foreground subagents the list may not show.
#   $2 (optional): tmux session to read the agent list from
#   $3 (optional): pre-fetched pane text, as for is_session_busy
count_active_subagents() {
    local jsonl="$1"
    local dir session_id now t f n=0 listed running
    dir="${jsonl%/*}"
    session_id="${jsonl##*/}"
    session_id="${session_id%.jsonl}"
    if [[ -n "${EPOCHSECONDS:-}" ]]; then now=$EPOCHSECONDS; else now=$(date +%s); fi
    # One stat for every file, as get_session_activity does: a session that
    # ran many agents keeps a transcript per agent, and a stat per file made
    # this the largest source of processes in a Navigator rebuild.
    local -a files=()
    for f in "${dir}/${session_id}/subagents"/*.jsonl; do
        [[ -f "$f" ]] && files+=("$f")
    done
    if ((${#files[@]} > 0)); then
        local out=""
        tower_capture out stat -c %Y -- "${files[@]}" 2>/dev/null || true
        tower_split_nonblank "$out"
        for t in "${TOWER_LINES[@]+"${TOWER_LINES[@]}"}"; do
            [[ "$t" =~ ^[0-9]+$ ]] || continue
            if ((now - t <= TOWER_BUSY_WINDOW)); then n=$((n + 1)); fi
        done
    fi
    if [[ -n "${2-}" ]]; then
        if [[ -n "${3+set}" ]]; then
            listed=$(pane_agent_count "$2" "$3")
        else
            listed=$(pane_agent_count "$2")
        fi
        # Rows of finished agents linger on screen; see
        # transcript_running_agents.
        if ((listed > 0)); then
            running=$(transcript_running_agents "$jsonl")
            ((listed > running)) && listed=$running
        fi
        ((listed > n)) && n=$listed
    fi
    echo "$n"
}

# Known project directories: every distinct transcript cwd that still
# exists, newest transcript activity first. Feeds the new-in-dir picker.
list_project_dirs() {
    local f cwd mtime
    for f in "$CLAUDE_PROJECTS_DIR"/*/*.jsonl; do
        [[ -f "$f" ]] || continue
        cwd=$(get_session_cwd "$f") || continue
        [[ -d "$cwd" ]] || continue
        case "$cwd" in
            "${TMPDIR:-/tmp}"/*) continue ;;
        esac
        mtime=$(stat -c %Y -- "$f" 2>/dev/null) || continue
        printf '%s\t%s\n' "$mtime" "$cwd"
    done | sort -k1,1nr | awk -F'\t' '!seen[$2]++ { print $2 }'
}

# A slash command reaches the transcript already expanded by Claude, as
#   <command-message>name</command-message><command-name>/name</command-name>
#   <command-args>the user's actual words</command-args>
# Only the args carry meaning; the rest is machinery. Unwrap to the args
# when present, otherwise drop the tags and keep whatever text remains.
_strip_command_markup() {
    local s="$1"
    # Boilerplate Claude prepends to prompts typed during a local command.
    # It precedes the real text, so drop the element and keep what follows.
    if [[ "$s" == *"<local-command-caveat>"* ]]; then
        if [[ "$s" == *"</local-command-caveat>"* ]]; then
            s="${s%%<local-command-caveat>*}${s#*</local-command-caveat>}"
        else
            s="${s%%<local-command-caveat>*}"
        fi
    fi
    if [[ "$s" == *"<command-args>"* ]]; then
        s="${s#*<command-args>}"
        s="${s%%</command-args>*}"
    elif [[ "$s" == *"<command-"* ]]; then
        # A bare command with no args. command-message/command-name wrap the
        # command's own identity, not the user's words, so drop each element
        # whole — keeping their text would title the row "init/init".
        local out="" head
        while [[ "$s" == *"<command-"* ]]; do
            head="${s%%<command-*}"
            out+="$head"
            s="${s#*<command-}"
            # Past this element's closing tag, if it has one.
            if [[ "$s" == *"</command-"* ]]; then
                s="${s#*</command-}"
                s="${s#*>}"
            else
                s="${s#*>}"
            fi
        done
        s="${out}${s}"
    fi
    while [[ "$s" == " "* ]]; do s="${s# }"; done
    while [[ "$s" == *" " ]]; do s="${s% }"; done
    printf '%s\n' "$s"
}

# Last-resort title for a session whose every prompt is a slash command:
# the command's argument ("/brainstorming make X nicer" -> "make X nicer").
# Preferred over falling through to the transcript, whose first message for
# such a session is the raw command expansion. Returns 1 when the command
# carries no argument (bare "/init" says nothing about the work).
_slash_command_argument() {
    local s="$1"
    s="${s//\\n/ }"
    s="${s//\\t/ }"
    s="${s//$'\t'/ }"
    s="${s//\\\"/\"}"
    s=$(_strip_command_markup "$s")
    while [[ "$s" == " "* ]]; do s="${s# }"; done
    [[ "$s" == /* ]] || return 1
    # Drop the command word; what follows is the user's own text.
    [[ "$s" == *" "* ]] || return 1
    s="${s#* }"
    _first_meaningful_sentence "$s"
}

# Reduce a raw prompt to the one line worth showing in a list: the first
# sentence, with the JSON escapes Claude stores flattened. Returns 1 for
# prompts that identify nothing — bare slash commands, pastes, and stock
# nudges — so callers can walk to the next prompt instead.
_first_meaningful_sentence() {
    local s="$1"
    # JSON strings carry newlines/tabs as literal \n / \t escapes.
    s="${s//\\n/ }"
    s="${s//\\t/ }"
    s="${s//$'\t'/ }"
    s="${s//\\\"/\"}"
    # Titles come from whatever the user typed at Claude, and rows are drawn
    # with printf into a width-budgeted frame. An escape sequence in that text
    # would repaint the list — colour bleeding into later rows, the cursor
    # moving — and str_display_width counts its bytes as visible cells, so the
    # row overflows too. Strip CSI runs, then any stray control byte.
    while [[ "$s" == *$'\033['* ]]; do
        local head="${s%%$'\033['*}" rest="${s#*$'\033['}"
        while [[ -n "$rest" && "$rest" != [a-zA-Z]* ]]; do rest="${rest:1}"; done
        s="${head}${rest:1}"
    done
    s="${s//[$'\001'-$'\037']/}"
    s="${s//$'\177'/}"
    tower_capture s _strip_command_markup "$s"
    # Leading whitespace, then a bare slash command (with or without args
    # on the same line) is a command invocation, not a description.
    while [[ "$s" == " "* ]]; do s="${s# }"; done
    [[ "$s" == /* ]] && return 1
    [[ "$s" == "["*"]"* ]] && return 1   # [Image #1], [Pasted text ...]

    # First sentence: split on the first Japanese or ASCII terminator.
    local first="$s"
    local marker
    for marker in '。' '？' '！' '. ' '? ' '! '; do
        if [[ "$first" == *"$marker"* ]]; then
            first="${first%%"$marker"*}"
        fi
    done
    while [[ "$first" == *" " ]]; do first="${first% }"; done

    # Stock nudges carry no information about what the session is for.
    case "$first" in
        continue | Continue | つづき | 続き | 続けて | go | Go | y | yes | ok | OK) return 1 ;;
    esac
    [[ ${#first} -ge 2 ]] || return 1
    printf '%s\n' "$first"
}

# First user prompt of a session, from Claude's own history file
# (~/.claude/history.jsonl: one {"display":...,"sessionId":...} line per
# prompt, oldest first — the same source Claude's resume picker shows).
# Distinguishes sessions that share a cwd. Returns 1 if unknown.
get_session_title() {
    local session_id="$1"
    local line title raw
    local -a displays=()
    if [[ -f "$CLAUDE_HISTORY_FILE" ]]; then
        local hist
        # In a list build, from the build's one pass over the history file
        # (_tower_history_prefill); else this session's own grep.
        if [[ -n "${TOWER_SNAP_READY:-}" && -n "${TOWER_HIST_READY:-}" && -n "${TOWER_HIST[$session_id]+set}" ]]; then
            hist="${TOWER_HIST[$session_id]}"
        else
            hist=$(grep -m 5 -F "\"sessionId\":\"${session_id}\"" -- "$CLAUDE_HISTORY_FILE" 2>/dev/null) || hist=""
        fi
        # First few prompts of this session, oldest first. The very first
        # one is often a bare slash command or a one-word nudge that says
        # nothing about the work — walk forward until something does.
        while IFS= read -r line; do
            # Pull "display":"..." out with bash's own matching. This used to
            # be `printf | grep -o`, i.e. two more processes for every history
            # line examined, on a path the list rebuild walks once per session.
            [[ "$line" == *'"display":"'* ]] || continue
            raw="${line#*\"display\":\"}"
            raw="${raw%%\"*}"
            displays+=("$raw")
            tower_capture title _first_meaningful_sentence "$raw" || continue
            printf '%s\n' "$title"
            return 0
        done <<<"$hist"

        # Every prompt was a slash command. Its argument is still a better
        # title than the transcript, which for these sessions holds only
        # Claude's raw command expansion.
        for raw in "${displays[@]}"; do
            title=$(_slash_command_argument "$raw") || continue
            printf '%s\n' "$title"
            return 0
        done
    fi
    # Fallback: first user message in the transcript. Sessions started
    # non-interactively (-p, SDK, subagent relaunch) never reach history.
    local jsonl
    jsonl=$(find_session_jsonl "$session_id") || return 1
    line=$(grep -m 1 '"type":"user"' -- "$jsonl" 2>/dev/null) || return 1
    # content is either a plain string or an array of blocks with "text".
    title=$(printf '%s\n' "$line" | grep -o '"content":"[^"]*"') \
        || title=$(printf '%s\n' "$line" | grep -o '"text":"[^"]*"') \
        || return 1
    title="${title#*:\"}"
    title="${title%\"}"
    [[ -n "$title" ]] || return 1
    # The raw-title fallback must never emit command expansion markup.
    _first_meaningful_sentence "$title" && return 0
    _slash_command_argument "$title" && return 0
    # Stripping can leave nothing at all — a message that was pure markup,
    # e.g. "<command-message>init</command-message><command-name>/init</…>".
    # Succeeding with an empty line would render a blank row: callers only
    # fall back to the id prefix on a non-zero exit, not on empty output.
    local stripped
    stripped=$(_strip_command_markup "$title")
    [[ -n "$stripped" ]] || return 1
    printf '%s\n' "$stripped"
}

# Display width in terminal cells, and truncation to a cell budget. CJK,
# kana and fullwidth punctuation take two cells each; counting characters
# instead makes a Japanese title overflow the row and wrap onto a second
# line.
#
# Both walk raw UTF-8 bytes rather than using ${#s} / ${s:i:1}: those are
# character-based only under a UTF-8 locale, and Tower runs under whatever
# the terminal has (the test container is ASCII, where bash would see one
# Japanese character as three). Lead byte decides the width: 1- and 2-byte
# sequences are one cell, 3- and 4-byte ones are two. The narrow 3-byte
# exceptions are rare enough in prompts to not warrant a range table.
# $2 < 0 measures; $2 >= 0 truncates to that many cells.
_utf8_walk() {
    _utf8_walk_set "$1" "$2"
    printf '%s\n' "$UTF8_WALK"
}

# The same, into UTF8_WALK, without a subshell: the Navigator measures and
# cuts every row of every rebuild. Call it bare.
UTF8_WALK=""
_utf8_walk_set() {
    local s="$1" max="$2"
    local i=0 n=${#s} lead nbytes cw acc=0 out=""
    local budget=$((max - 1))
    while ((i < n)); do
        printf -v lead '%d' "'${s:$i:1}"
        ((lead < 0)) && lead=$((lead + 256))
        if ((lead < 0x80)); then
            nbytes=1 cw=1
        elif ((lead < 0xE0)); then
            nbytes=2 cw=1
        elif ((lead < 0xF0)); then
            nbytes=3 cw=2
        else
            nbytes=4 cw=2
        fi
        if ((max >= 0 && acc + cw > budget)); then
            UTF8_WALK="${out}…"
            return 0
        fi
        ((max >= 0)) && out+="${s:$i:$nbytes}"
        acc=$((acc + cw))
        i=$((i + nbytes))
    done
    if ((max >= 0)); then
        UTF8_WALK="$out"
    else
        UTF8_WALK="$acc"
    fi
}

str_display_width() {
    _str_display_width_set "$1"
    echo "$STR_DISPLAY_W"
}

# Width into STR_DISPLAY_W. Call it bare.
#
# Counted with substitutions rather than walked byte by byte: the same rule
# as _utf8_walk (a 1- or 2-byte sequence is one cell, a 3- or 4-byte one two),
# as arithmetic on byte counts. Every sequence has one lead byte; dropping
# the continuation bytes (0x80-0xBF) leaves one byte per character, and the
# leads of 0xE0 and up are the two-cell ones. The walk cost several
# milliseconds a row on a Japanese title, three times a row (#97).
_str_display_width_set() {
    local LC_ALL=C s="$1" chars wide
    s="${s//[$'\x80'-$'\xbf']/}"
    chars=${#s}
    s="${s//[$'\xe0'-$'\xff']/}"
    wide=$((chars - ${#s}))
    STR_DISPLAY_W=$((chars + wide))
}

# Truncate to at most $2 display cells, appending an ellipsis when cut.
truncate_display() {
    _truncate_display_set "$1" "$2"
    printf '%s\n' "$TRUNCATED"
}

# The same into TRUNCATED. Call it bare.
TRUNCATED=""
_truncate_display_set() {
    local s="$1" max="$2"
    # _utf8_walk treats a negative max as "measure, don't cut" and returns the
    # width as a number. Callers here always mean "cut": navigator-list.sh
    # computes budget - name_w - 3, which goes negative on a long session name
    # in a narrow pane, and would then have printed the digit count as the row
    # label. Clamp instead.
    ((max < 0)) && max=0
    _str_display_width_set "$s"
    if ((STR_DISPLAY_W <= max)); then
        TRUNCATED="$s"
        return 0
    fi
    LC_ALL=C _utf8_walk_set "$s" "$max"
    TRUNCATED="$UTF8_WALK"
}

# --- Unread tracking -------------------------------------------------------
# seen/<tower_id> stores the activity epoch last shown to the user (i.e. the
# session was selected in the Navigator, whose view pane displays it live).
# A session whose transcript moved past that epoch has output the user has
# not looked at yet -> unread mark once it stops working.
TOWER_SEEN_DIR="${CLAUDE_TOWER_SEEN_DIR:-${TOWER_NAV_STATE_DIR:-/tmp/claude-tower}/seen}"

# Record the session's current activity as seen.
mark_session_seen() {
    local session_id="$1"
    local jsonl
    _memo_cid "$session_id"
    _memo_jsonl "$MEMO_CID" || return 0
    jsonl="$MEMO_JSONL"
    mkdir -p "$TOWER_SEEN_DIR" 2>/dev/null || return 0
    _memo_activity "$jsonl"
    printf '%s\n' "$MEMO_ACTIVITY" >"${TOWER_SEEN_DIR}/${session_id}" 2>/dev/null || true
}

# Baseline a session the Navigator sees for the first time. Without this a
# never-selected session has no seen mark, so its busy->stop transition
# could not be detected as unread. No-op if a mark already exists.
init_session_seen() {
    local session_id="$1"
    [[ -f "${TOWER_SEEN_DIR}/${session_id}" ]] && return 0
    mark_session_seen "$session_id"
}

# 0 (unread) when activity moved past the seen mark. Busy sessions are the
# caller's business - it shows a spinner instead of the unread mark.
# Reads the live transcript, the one mark_session_seen took the mark from:
# after /clear the launch id's transcript stops moving, and comparing that
# one hid every later output (#87).
is_session_unread() {
    local session_id="$1"
    local seen_file="${TOWER_SEEN_DIR}/${session_id}"
    [[ -f "$seen_file" ]] || return 1
    local jsonl activity seen
    _memo_cid "$session_id"
    _memo_jsonl "$MEMO_CID" || return 1
    jsonl="$MEMO_JSONL"
    _memo_activity "$jsonl"
    activity="$MEMO_ACTIVITY"
    read -r seen <"$seen_file" 2>/dev/null || [[ -n "${seen:-}" ]] || return 1
    [[ "$seen" =~ ^[0-9]+$ ]] || return 1
    ((activity > seen))
}

# "2m ago" / "3h ago" / "5d ago"
format_relative_time() {
    local epoch="$1" now diff
    now=$(date +%s)
    diff=$((now - epoch))
    if ((diff < 3600)); then
        echo "$((diff / 60))m ago"
    elif ((diff < 86400)); then
        echo "$((diff / 3600))h ago"
    else
        echo "$((diff / 86400))d ago"
    fi
}
