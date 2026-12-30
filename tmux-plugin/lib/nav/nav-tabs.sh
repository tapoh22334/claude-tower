#!/usr/bin/env bash
# shellcheck shell=bash
# nav-tabs.sh - Filter tabs over the list: All, Ask, Reply, Done (#213).
#
# A tab is a way of looking at the same list, not a list of its own. The
# arrays (SESSION_IDS and friends) always hold every row: the optimistic
# edits write them back to the cache, so a filtered copy would drop rows
# from the cache for every other tab. Only drawing and cursor movement
# consult the tab, through the visibility mask built here.
#
# Which tab a session belongs to is settled by the background rebuild
# (session_attention reads the screen; the key loop must not) and carried
# in the cache, keyed by session id, so a row inserted by an optimistic edit
# needs no bookkeeping here: an id with no entry is in All only.

declare -ga NAV_TABS=(all ask reply "done")
declare -ga NAV_TAB_LABELS=(All Ask Reply Done)
NAV_TAB_INDEX=0

# session id -> ask | reply | done ("" or absent = All only).
declare -gA SESSION_TAB=()

# 1 once the rows carry their tabs. The synchronous builds (the first frame,
# a lost cache) skip them, and until a background rebuild lands every count
# would read 0 — which looked like "nothing is waiting" rather than "not
# worked out yet". While 0 the bar shows … and an empty tab says it is
# still loading.
NAV_TABS_READY=0

# Set when a tab was chosen that matched nothing: the cursor's row is then
# hidden like every other, and row actions are ignored until a row matches.
NAV_TAB_PARKED=0

# Visibility mask over SESSION_IDS, and the count of session rows per tab.
declare -ga NAV_VISIBLE=()
declare -gA NAV_TAB_COUNT=()
NAV_VISIBLE_ROWS=0

nav_tab() { printf '%s' "${NAV_TABS[$NAV_TAB_INDEX]}"; }

# Which tab session $1 belongs to, from its attention and done mark.
#   $1 session id   $2 state from list_all_sessions (before newmsg)
#   $3 (optional) 1 / 0: whether it is marked done, when the caller has
#      asked already; asked here when omitted
# Sets NAV_ROW_TAB. Call it bare: session_attention's globals are read.
nav_row_tab_for() {
    local sid="$1" state="$2" done_mark="${3-}"
    NAV_ROW_TAB=""
    case "$state" in
        dead | lost)
            NAV_ROW_TAB="done"
            return 0
            ;;
    esac
    # Done wins over waiting: a finished session sits at its prompt, but
    # what it wants is its summary read and the row closed, not a reply.
    if [[ -z "$done_mark" ]]; then
        done_mark=0
        session_done_current "$sid" && done_mark=1
    fi
    if ((done_mark)); then
        NAV_ROW_TAB="done"
        return 0
    fi
    [[ "$state" != dormant ]] || return 0
    session_attention "$sid" "$state" || return 0
    case "$ATTENTION" in
        needs_approval) NAV_ROW_TAB=ask ;;
        needs_reply) NAV_ROW_TAB=reply ;;
    esac
    return 0
}

# Fill NAV_VISIBLE / NAV_TAB_COUNT / NAV_VISIBLE_ROWS for the current tab.
# $1 = the cursor's index, kept visible (with its project row) while the
# tab is not parked, so a row the person is on does not vanish under the
# cursor when it stops matching (answered, say) — it goes when the cursor
# leaves. -1 = none. So the row the selection names is always on screen,
# except on a parked tab, where row keys are ignored instead. Pure bash,
# no forks: it runs on every frame and key.
_nav_tab_visibility() {
    local keep="${1:--1}" tab i id t proj=-1 head=-1
    tab=${NAV_TABS[$NAV_TAB_INDEX]}
    NAV_VISIBLE=()
    NAV_TAB_COUNT=([all]=0 [ask]=0 [reply]=0 [done]=0)
    NAV_VISIBLE_ROWS=0
    ((NAV_TAB_PARKED)) && keep=-1
    for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
        id="${SESSION_IDS[$i]}"
        if ((BROKEN_START >= 0 && i == BROKEN_START)); then
            proj=-1
            head=-1
        fi
        # A group's heading (#239) shows with any row under it. One with a
        # conductor is that session's row, and is counted as such below.
        if [[ -n "${NAV_ROW_HEAD[$i]:-}" ]]; then
            proj=-1
            head=$i
            if _row_is_group "$id"; then
                if [[ "$tab" == all || $i -eq $keep ]]; then NAV_VISIBLE[i]=1; else NAV_VISIBLE[i]=0; fi
                continue
            fi
        fi
        if _row_is_project "$id"; then
            proj=$i
            # The cursor's row is kept on any kind of row: a project row
            # the cursor rests on stays drawn after its last match leaves.
            if [[ "$tab" == all || $i -eq $keep ]]; then
                NAV_VISIBLE[i]=1
                ((head >= 0)) && NAV_VISIBLE[head]=1
            else
                NAV_VISIBLE[i]=0
            fi
            continue
        fi
        t="${SESSION_TAB[$id]:-}"
        NAV_TAB_COUNT[all]=$((NAV_TAB_COUNT[all] + 1))
        [[ -n "$t" ]] && NAV_TAB_COUNT[$t]=$((${NAV_TAB_COUNT[$t]:-0} + 1))
        if [[ "$tab" == all || "$t" == "$tab" || $i -eq $keep ]]; then
            NAV_VISIBLE[i]=1
            ((proj >= 0)) && NAV_VISIBLE[proj]=1
            ((head >= 0)) && NAV_VISIBLE[head]=1
        else
            NAV_VISIBLE[i]=0
        fi
    done
    for ((i = 0; i < ${#NAV_VISIBLE[@]}; i++)); do
        ((NAV_VISIBLE[i])) && NAV_VISIBLE_ROWS=$((NAV_VISIBLE_ROWS + 1))
    done
    return 0
}

# 0 when the current tab shows no row at all: row actions have nothing to
# act on (the cursor's index points at a hidden row).
nav_tab_empty() {
    _nav_tab_visibility "${1:--1}"
    ((NAV_VISIBLE_ROWS == 0))
}

# Index of the next visible row from $2 in direction $1 (down|up), wrapping;
# $2 itself when nothing else is visible. Into NAV_TAB_STEP.
_nav_tab_step() {
    local dir="$1" from="$2" n=${#SESSION_IDS[@]} i k
    NAV_TAB_STEP=$from
    ((n == 0)) && return 0
    _nav_tab_visibility "$from"
    for ((k = 1; k <= n; k++)); do
        if [[ "$dir" == down ]]; then
            i=$(((from + k) % n))
        else
            i=$(((from - k % n + n) % n))
        fi
        if ((NAV_VISIBLE[i])); then
            NAV_TAB_STEP=$i
            return 0
        fi
    done
    return 0
}

# First (or with $1 = last, last) visible row, preferring a session the tab
# is about over the rows shown above it; -1 when none. Into NAV_TAB_PICK.
_nav_tab_pick() {
    local which="${1:-first}" n=${#SESSION_IDS[@]} i k
    NAV_TAB_PICK=-1
    for ((k = 0; k < n; k++)); do
        if [[ "$which" == last ]]; then i=$((n - 1 - k)); else i=$k; fi
        ((NAV_VISIBLE[i])) || continue
        if ((NAV_TAB_INDEX > 0)) &&
            [[ "${SESSION_TAB[${SESSION_IDS[$i]}]:-}" != "${NAV_TABS[$NAV_TAB_INDEX]}" ]]; then
            continue
        fi
        NAV_TAB_PICK=$i
        return 0
    done
    for ((i = 0; i < n; i++)); do
        if ((NAV_VISIBLE[i])); then
            NAV_TAB_PICK=$i
            return 0
        fi
    done
    return 0
}

# Switch tab ($1 = next|prev) and put the cursor on the new tab's first row
# unless the row it is on matches the new tab too. Publishes NAV_NEW_INDEX.
nav_tab_cycle() {
    local dir="$1" current="$2" n=${#NAV_TABS[@]} tab
    if [[ "$dir" == prev ]]; then
        NAV_TAB_INDEX=$(((NAV_TAB_INDEX + n - 1) % n))
    else
        NAV_TAB_INDEX=$(((NAV_TAB_INDEX + 1) % n))
    fi
    NAV_TAB_PARKED=0
    NAV_NEW_INDEX=$current
    tab=$(nav_tab)
    local id="${SESSION_IDS[$current]:-}"
    if [[ "$tab" == all ]] ||
        { [[ -n "$id" ]] && ! _row_is_project "$id" && [[ "${SESSION_TAB[$id]:-}" == "$tab" ]]; }; then
        return 0
    fi
    _nav_tab_visibility -1
    _nav_tab_pick first
    if ((NAV_TAB_PICK < 0)); then
        NAV_TAB_PARKED=1
        return 0
    fi
    NAV_NEW_INDEX=$NAV_TAB_PICK
    set_nav_selected "${SESSION_IDS[$NAV_NEW_INDEX]}"
    signal_view_moved
    return 0
}

# Back to All (search and jump look through every row).
nav_tab_reset() {
    NAV_TAB_INDEX=0
    NAV_TAB_PARKED=0
}

# A parked tab whose first match has arrived (a rebuild landed): unpark and
# put the cursor on it. Publishes NAV_NEW_INDEX; returns 1 when nothing
# changed.
nav_tab_unpark() {
    ((NAV_TAB_PARKED)) || return 1
    _nav_tab_visibility -1
    _nav_tab_pick first
    ((NAV_TAB_PICK >= 0)) || return 1
    NAV_TAB_PARKED=0
    NAV_NEW_INDEX=$NAV_TAB_PICK
    set_nav_selected "${SESSION_IDS[$NAV_NEW_INDEX]}"
    signal_view_update_async
    return 0
}

# The tab bar line, "All 18  Ask 2  Reply 5  Done 3", the current tab in
# reverse video. Segments are dropped from the right rather than let the
# line wrap in a narrow pane: the frame budgets this line as one row.
# Needs _nav_tab_visibility to have run this frame. Into NAV_TAB_BAR.
_nav_tab_bar() {
    local cols="$1" i seg used=0 w out=""
    for ((i = 0; i < ${#NAV_TABS[@]}; i++)); do
        seg="${NAV_TAB_LABELS[$i]} ${NAV_TAB_COUNT[${NAV_TABS[$i]}]:-0}"
        ((i > 0 && !NAV_TABS_READY)) && seg="${NAV_TAB_LABELS[$i]} …"
        w=$((${#seg} + 2))
        ((used + w > cols)) && break
        used=$((used + w))
        if ((i == NAV_TAB_INDEX)); then
            out+="${NAV_C_SELECTED} ${seg} ${NAV_C_NORMAL}"
        elif ((i > 0 && !NAV_TABS_READY)) || [[ "${NAV_TAB_COUNT[${NAV_TABS[$i]}]:-0}" == 0 ]]; then
            out+=" ${NAV_C_DIM}${seg}${NAV_C_NORMAL} "
        else
            out+=" ${seg} "
        fi
    done
    NAV_TAB_BAR="$out"
    NAV_TAB_BAR_W=$used
}
