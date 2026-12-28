#!/usr/bin/env bash
# shellcheck shell=bash
# nav-build.sh - Building the session arrays the rest of the list reads.
#
# Owns SESSION_IDS and its parallel arrays, the per-row label and project
# directory, the group ordering, and the scan that fills them in.

# ============================================================================
# Session List Management
# ============================================================================

# Session arrays
declare -a SESSION_IDS=()
declare -a SESSION_DISPLAYS=()
# Project dir per row ("" for broken rows) and the group-header text to
# print before a row ("" = row continues the previous group).
declare -a SESSION_DIRS=()
declare -a SESSION_HEADERS=()
# Index into SESSION_IDS where broken (dead/lost) sessions start; -1 = none
BROKEN_START=-1

# Row label inside a project group: the group header already names the
# directory, so the row shows the conversation title (what distinguishes
# sessions sharing a project), plus " (name)" when the registry has one.
_session_label() {
    local session_id="$1"
    local claude_id label="" name=""
    # Bare calls and setters throughout (lib/list-snapshot.sh): this runs
    # for every row of every rebuild, and each $(...) is a fork.
    _memo_cid "$session_id"
    claude_id="$MEMO_CID"

    # A registry name is the user's own words for this session — when one
    # exists it IS the label, no title needed.
    if load_metadata "$session_id" 2>/dev/null && [[ -n "$META_SESSION_NAME" ]]; then
        name="$META_SESSION_NAME"
    fi
    label=""
    _memo_title "$claude_id" && label="$MEMO_TITLE"
    [[ -z "$label" ]] && label="${claude_id:0:7}"
    # Two panes on one conversation (#176): say so on both rows, ahead of
    # the name so truncation cannot hide it. ASCII: tmux and
    # str_display_width agree on its width.
    if is_conversation_shared "$session_id"; then
        name="[dup] ${name:-$label}"
    fi

    # The session's profile mark, ahead of the title (and ahead of [dup]):
    # "claude" has none, so a claude row stays exactly as it was. The mark is
    # fixed — the title is cut first.
    local prof="" prof_plain=""
    if profile_of_set "$session_id"; then
        prof_plain="[${PROFILE_OF}] "
        prof="${NAV_C_DIM}${prof_plain}${NAV_C_NORMAL}"
    fi

    # Budget: content width minus the indent (2), the state icon and its
    # space (2), the selected row's trailing space (1) and the badge column
    # with its space, when the list has one.
    # Cut by display cells — a Japanese title counted in characters
    # overflows the row and wraps onto a second line.
    local width budget
    _content_width >/dev/null
    width="$_NAV_WIDTH_CACHE"
    budget=$((width - 5 - ${2:-0}))
    ((NAV_BADGE_W > 0)) && budget=$((budget - NAV_BADGE_W - 1))
    ((budget < 20)) && budget=20
    if [[ -n "$prof" ]]; then
        budget=$((budget - ${#prof_plain}))
        ((budget < 4)) && budget=4
    fi

    if [[ -n "$name" ]]; then
        # "name — title", with the name never sacrificed to the title.
        local name_w
        _str_display_width_set "$name"
        name_w="$STR_DISPLAY_W"
        if ((name_w + 6 >= budget)); then
            _truncate_display_set "$name" "$budget"
            printf '%s%s\n' "$prof" "$TRUNCATED"
            return 0
        fi
        _truncate_display_set "$label" $((budget - name_w - 3))
        printf '%s%s — %s\n' "$prof" "$name" "$TRUNCATED"
        return 0
    fi
    _truncate_display_set "$label" "$budget"
    printf '%s%s\n' "$prof" "$TRUNCATED"
}

# Badges for a busy row, shown right after the state icon: "✦N" for running
# agents, "⚙N" for background shells (#133), "" for neither. One capture of
# Claude's pane serves both counts.
_session_badges() {
    local sid="$1" jsonl text agents out=""
    _memo_cid "$sid"
    _memo_jsonl "$MEMO_CID" || return 0
    jsonl="$MEMO_JSONL"
    if tower_snapshot_pane "$sid"; then
        text="$TOWER_PANE_TEXT"
    else
        text=$(session_tmux capture-pane -t "${sid}:^" -p 2>/dev/null) || text=""
    fi
    tower_capture agents count_active_subagents "$jsonl" "$sid" "$text"
    # Bare call: PANE_SHELLS is read right below.
    _pane_scan "$text"
    ((agents > 0)) && out="${NAV_C_DIM}✦${agents}${NAV_C_NORMAL}"
    if ((PANE_SHELLS > 0)); then
        [[ -n "$out" ]] && out+=" "
        out+="${NAV_C_DIM}⚙${PANE_SHELLS}${NAV_C_NORMAL}"
    fi
    printf '%s' "$out"
}

# Project dir of a session ("" when unknown).
#
# The transcript is the authority — it is where the session actually is, and
# it keeps up if the session outlives the directory it was launched from. But
# it does not exist for the first seconds of a new session, and a row with no
# directory lands in the unknown group at the bottom of the list only to jump
# to its real project once the transcript appears. So fall back to the launch
# dir recorded at registration, and only for as long as the transcript has
# nothing to say.
#
# A worktree's sessions are listed under its repository (#154), so this is
# the working dir (_session_cwd) with the worktree replaced; stub
# _session_cwd in tests and both follow.
_session_dir() {
    local cwd
    cwd=$(_session_cwd "$1")
    [[ -n "$cwd" ]] && cwd=$(project_root_dir "$cwd")
    printf '%s\n' "$cwd"
}

# Where the session actually runs: a worktree stays a worktree here.
_session_cwd() {
    session_cwd_dir "$1"
}

# ----------------------------------------------------------------------------
# Project rows (value/002-project-rows)
#
# A project's header is a row of its own: id "dir:<path>", display = the
# header text, SESSION_DIRS = the path. It exists for every registered
# project, with or without sessions, so the cursor can rest on it and a
# project does not vanish with its last session. SESSION_HEADERS is kept
# for the cache format but is always "" now.
# ----------------------------------------------------------------------------
# In the group view (nav-groups.sh) a project can have a row per group, so
# its id names the group too: dir@<gid>:<path>.
_row_is_project() { [[ "${1:-}" == dir:* || "${1:-}" == dir@* ]]; }
_row_project_dir() { printf '%s' "${1#dir*:}"; }
_project_row_id() { printf 'dir:%s' "$1"; }

# Sessions currently listed under project dir $1 (live rows only).
_project_member_count() {
    local d="$1" i n=0
    for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
        [[ "${SESSION_DIRS[$i]}" == "$d" ]] || continue
        _row_is_project "${SESSION_IDS[$i]}" && continue
        _row_is_group "${SESSION_IDS[$i]}" && continue
        n=$((n + 1))
    done
    echo "$n"
}

# Build session list: normal states first, broken (dead/lost) last.
# Sort key for a project group: "1\t" for the unknown (empty) dir so it sinks
# to the bottom whatever it is called, else "0<basename>\t<dir>" so groups
# order by project name and two same-named projects stay apart by path.
_group_sort_key() {
    local d="$1" base
    if [[ -z "$d" ]]; then
        printf '1\t\n'
        return 0
    fi
    base="${d%/}"
    base="${base##*/}"
    [[ -z "$base" ]] && base="/"
    printf '0%s\t%s\n' "$base" "$d"
}

# 0 if group dir $1 sorts before group dir $2 (same collation as the rebuild).
_group_sorts_before() {
    local a b first
    a=$(_group_sort_key "$1")
    b=$(_group_sort_key "$2")
    [[ "$a" == "$b" ]] && return 1
    first=$(printf '%s\n%s\n' "$a" "$b" | LC_ALL=C sort -f | head -n 1)
    [[ "$first" == "$a" ]]
}

# $1 = "notabs": leave the filter tabs (#213) out. They read every pane
# (about 0.1 s a session), which only the background rebuild can afford;
# the synchronous builds (the first frame, a lost cache) skip them and the
# next background rebuild fills them in.
build_session_list() {
    local with_tabs=1
    [[ "${1:-}" == notabs ]] && with_tabs=0
    NAV_LAID_OUT=0
    SESSION_IDS=()
    SESSION_DISPLAYS=()
    SESSION_DIRS=()
    SESSION_HEADERS=()
    SESSION_TAB=()
    NAV_TABS_READY=$with_tabs
    BROKEN_START=-1

    local -a raw_ids=() raw_displays=() raw_dirs=()
    local -a broken_ids=() broken_displays=()
    local session_id state label selected

    # Re-read the terminal width once for this pass. Read here, in this
    # shell, so the rows composed in subshells below find it cached.
    _reset_width_cache
    _content_width >/dev/null

    # Snapshot the live-process table ONCE for this whole build. The per-dir
    # unmanaged-process count would otherwise rescan ~/.claude/sessions (a
    # kill -0 + grep per entry) once for every project group; one snapshot,
    # reused, replaces N full rescans per refresh.
    # Resolve which session each pane is really running, once for this
    # build (see live_claude_id). Bare call: it writes globals, the process
    # table among them.
    build_live_id_map
    local live_procs="$LIVE_PROCS_TABLE"
    # Every session and its pane, in one tmux process (lib/list-snapshot.sh).
    # Dropped at the end: the list loop lives on after a synchronous build.
    tower_snapshot_take
    tower_memo_prefill

    # The selected session's output counts as seen only while the person is
    # inside it (NAV_IN_VIEW, set by i/Enter, #141); a cursor resting on the
    # row does not. Everything else gets a baseline mark so a later
    # busy->stop transition can be flagged as unread.
    selected=""
    [[ -n "${NAV_IN_VIEW:-}" ]] && selected=$(get_nav_selected)

    # Two passes. The first settles each row's state, icon and badges; the
    # second composes the rows, once the badge column's width (the widest
    # badge in the list) is known, so every title starts in one column.
    local icon badges i is_done row="" key=""
    local -a raw_icons=() raw_badges=() raw_starting=() raw_worktree=()
    local cwd dir
    local -a broken_icons=()
    NAV_BADGE_W=0
    while IFS=: read -r session_id state; do
        [[ -z "$session_id" ]] && continue
        if [[ "$session_id" == "$selected" ]]; then
            mark_session_seen "$session_id"
        else
            init_session_seen "$session_id"
        fi
        # Asked once: the tab and the ✔ icon below both need it.
        is_done=0
        case "$state" in
            dead | lost) ;;
            *) session_done_current "$session_id" && is_done=1 ;;
        esac
        # The filter tab (#213), from the state as listed: newmsg below is
        # this list's own overlay, not something session_attention knows.
        if ((with_tabs)); then
            nav_row_tab_for "$session_id" "$state" "$is_done"
            [[ -n "$NAV_ROW_TAB" ]] && SESSION_TAB["$session_id"]=$NAV_ROW_TAB
        fi

        # Unread is a state, shown by the • left icon like any other.
        #
        # busy and starting are deliberately not on this list. Neither can
        # have unread output to report: busy is still producing it, and
        # starting has no transcript to have produced any. starting also
        # expires on its own, so it cannot strand a row that never updates.
        if [[ "$state" == "active" || "$state" == "dormant" || "$state" == "external" ]] &&
            is_session_unread "$session_id"; then
            state="newmsg"
        fi
        badges=""
        # tower_capture: $(...) without the fork (lib/list-snapshot.sh).
        [[ "$state" == "busy" ]] && tower_capture badges _session_badges "$session_id"

        case "$state" in
            busy)    icon="${NAV_C_ACCENT}${SPIN_PLACEHOLDER}${NAV_C_NORMAL}" ;;
            starting) icon="${NAV_C_DIM}${ICON_STATE_STARTING}${NAV_C_NORMAL}" ;;
            newmsg)  icon="${NAV_C_ACTIVE}${ICON_STATE_NEWMSG}${NAV_C_NORMAL}" ;;
            active)  icon="${ICON_STATE_ACTIVE}" ;;
            external) icon="${NAV_C_EXTERNAL}◇${NAV_C_NORMAL}" ;;
            dormant) icon="${NAV_C_DORMANT}○${NAV_C_NORMAL}" ;;
            dead)
                broken_ids+=("$session_id")
                broken_icons+=("${NAV_C_ERROR}✗${NAV_C_NORMAL}")
                continue
                ;;
            lost)
                broken_ids+=("$session_id")
                broken_icons+=("${NAV_C_ERROR}?${NAV_C_NORMAL}")
                continue
                ;;
            *) continue ;;
        esac
        # A session Tower created and nobody has opened yet (#151) shows ✚
        # in place of whatever it is doing; ◐ keeps its few seconds, since
        # the row says "starting…" then anyway.
        if [[ "$state" != "starting" ]] && is_session_new "$session_id"; then
            icon="${NAV_C_ACCENT}${ICON_STATE_NEW}${NAV_C_NORMAL}"
        fi
        # A session that finished its work (#186) shows ✔ until the owner has
        # read its summary and removed it, over ✚ and whatever it is doing:
        # "finished, read me" is the one thing the row has to say.
        if ((is_done)); then
            icon="${NAV_C_DONE}${ICON_STATE_DONE}${NAV_C_NORMAL}"
        fi
        raw_ids+=("$session_id")
        # One transcript read for both the group and the worktree mark.
        tower_capture cwd _session_cwd "$session_id"
        dir="$cwd"
        # Memo: sessions share a few dozen directories between them.
        if [[ -n "$cwd" ]]; then
            _memo_project_root "$cwd"
            dir="$MEMO_PROOT"
        fi
        raw_dirs+=("$dir")
        if [[ "$dir" != "$cwd" ]]; then raw_worktree+=(1); else raw_worktree+=(""); fi
        raw_icons+=("$icon")
        raw_badges+=("$badges")
        if [[ "$state" == "starting" ]]; then raw_starting+=(1); else raw_starting+=(""); fi
        if [[ -n "$badges" ]]; then
            _badge_cells "$badges"
            ((NAV_BADGE_CELLS > NAV_BADGE_W)) && NAV_BADGE_W=$NAV_BADGE_CELLS
        fi
    done < <(list_all_sessions)

    for ((i = 0; i < ${#raw_ids[@]}; i++)); do
        if [[ -n "${raw_worktree[$i]}" ]]; then
            # In a worktree of the group's repository (#154): marked, the
            # mark and its space taken out of the title's budget.
            tower_capture label _session_label "${raw_ids[$i]}" 2
            label="${NAV_C_DIM}${ICON_GIT}${NAV_C_NORMAL} ${label}"
        else
            tower_capture label _session_label "${raw_ids[$i]}"
        fi
        if [[ -n "${raw_starting[$i]}" ]]; then
            # Claude is launching and has written nothing yet, so there is
            # no title to show. Say so rather than showing a bare short id
            # that looks like an ordinary row.
            label="${NAV_C_DIM}${label} — starting…${NAV_C_NORMAL}"
        fi
        tower_capture row _compose_row "${raw_icons[$i]}" "$label" "${raw_badges[$i]}"
        raw_displays+=("$row")
    done
    for ((i = 0; i < ${#broken_ids[@]}; i++)); do
        tower_capture label _session_label "${broken_ids[$i]}"
        tower_capture row _compose_row "${broken_icons[$i]}" "$label" ""
        broken_displays+=("$row")
    done
    # The table is this build's. Actions run later in this shell (resume's
    # "already running elsewhere?" check) must see a fresh one.
    LIVE_PROCS_READY=""
    # The snapshot is kept until the groups below are built: dropped here,
    # every group header, sort key and process count after it went back to
    # $(...), four forks per project (#226). It is dropped at the end.

    # Regroup by project dir: groups sorted by project name so the order is
    # stable across refreshes, with the unknown-dir group pinned last; rows
    # within a group by id. Each group starts with its header row.
    #
    # The groups are the union of the dirs the sessions are in and the
    # project registry, so a registered project with no session still gets
    # its header row. A missing registry (first run after the upgrade) is
    # seeded from the sessions on screen, so no group disappears on upgrade.
    local -a dirs_seen=()
    local d seen_d found i j header extern
    if [[ ! -f "$TOWER_PROJECTS_FILE" ]]; then
        for ((i = 0; i < ${#raw_ids[@]}; i++)); do
            if [[ -n "${raw_dirs[$i]}" ]]; then
                register_project "${raw_dirs[$i]}" 2>/dev/null || true
            fi
        done
    fi
    # "${a[@]+"${a[@]}"}" rather than "${a[@]:-}": the latter yields one ""
    # element for an empty array, which matched the unknown dir "" and
    # dropped a session with no known dir when it was the first raw row.
    for d in "${raw_dirs[@]+"${raw_dirs[@]}"}"; do
        found=0
        for seen_d in "${dirs_seen[@]+"${dirs_seen[@]}"}"; do
            if [[ "$seen_d" == "$d" ]]; then found=1; fi
        done
        if [[ $found -eq 1 ]]; then continue; fi
        dirs_seen+=("$d")
    done
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        # A worktree path registered before #154 is its repository's.
        _memo_project_root "$d"
        d="$MEMO_PROOT"
        found=0
        for seen_d in "${dirs_seen[@]+"${dirs_seen[@]}"}"; do
            if [[ "$seen_d" == "$d" ]]; then found=1; fi
        done
        if [[ $found -eq 1 ]]; then continue; fi
        dirs_seen+=("$d")
    done < <(list_projects)

    # Groups are ordered by _group_sort_key: unknown last, then project name,
    # ties broken by the full path so two same-named projects stay apart.
    if [[ ${#dirs_seen[@]} -gt 0 ]]; then
        local -a sort_keys=()
        for seen_d in "${dirs_seen[@]}"; do
            tower_capture key _group_sort_key "$seen_d"
            sort_keys+=("$key")
        done
        mapfile -t dirs_seen < <(printf '%s\n' "${sort_keys[@]}" | LC_ALL=C sort -f | cut -f2-)
    fi

    # Every row's index in id order (strcmp, LC_ALL=C), one sort for the
    # whole build rather than one per group: a group takes its rows from it
    # in that order.
    local -a id_order=()
    if [[ ${#raw_ids[@]} -gt 0 ]]; then
        mapfile -t id_order < <(for ((j = 0; j < ${#raw_ids[@]}; j++)); do
            printf '%s\t%s\n' "${raw_ids[$j]}" "$j"
        done | LC_ALL=C sort -t $'\t' -k1,1 | cut -f2)
    fi

    for ((i = 0; i < ${#dirs_seen[@]}; i++)); do
        d="${dirs_seen[$i]}"

        tower_capture extern count_unregistered_processes_in_dir "$d" "$live_procs"
        tower_capture header _compose_group_header "$d" "$extern" "${dirs_seen[@]}"

        # The header row first.
        tower_capture key _project_row_id "$d"
        SESSION_IDS+=("$key")
        SESSION_DISPLAYS+=("$header")
        SESSION_DIRS+=("$d")
        SESSION_HEADERS+=("")

        # Rows inside a group are ordered by id (strcmp). list_all_sessions
        # hands us live tmux rows in tmux's name order followed by the
        # dormant .meta-only rows, i.e. two blocks; a row seated optimistically
        # by _remember_session_row cannot know which block a neighbour is in,
        # so the one order both sides can compute is plain id order. That is
        # what keeps a freshly made row from moving when this rebuild lands.
        # id_order (above) is every row in that order, sorted once per build.
        for j in "${id_order[@]+"${id_order[@]}"}"; do
            [[ "${raw_dirs[$j]}" == "$d" ]] || continue
            SESSION_IDS+=("${raw_ids[$j]}")
            SESSION_DISPLAYS+=("${raw_displays[$j]}")
            SESSION_DIRS+=("$d")
            SESSION_HEADERS+=("")
        done
    done

    if [[ ${#broken_ids[@]} -gt 0 ]]; then
        BROKEN_START=${#SESSION_IDS[@]}
        local k
        for ((k = 0; k < ${#broken_ids[@]}; k++)); do
            SESSION_IDS+=("${broken_ids[$k]}")
            SESSION_DISPLAYS+=("${broken_displays[$k]}")
            SESSION_DIRS+=("")
            SESSION_HEADERS+=("")
        done
    fi
    tower_snapshot_drop
}

# Get current selection index from state
# _session_listed ID — is ID one of the rows this loop currently knows?
# Distinguishes "selected something else" from "selected something new"
# (an outside writer such as Tile), which get_selection_index
# cannot: it answers 0 for both.
_session_listed() {
    local want="$1" id
    for id in "${SESSION_IDS[@]:-}"; do
        [[ "$id" == "$want" ]] && return 0
    done
    return 1
}

get_selection_index() {
    local selected
    selected=$(get_nav_selected)

    if [[ -z "$selected" ]]; then
        echo 0
        return
    fi

    local i=0
    for id in "${SESSION_IDS[@]:-}"; do
        if [[ "$id" == "$selected" ]]; then
            echo "$i"
            return
        fi
        ((i++)) || true
    done

    # Not found, return 0
    echo 0
}
