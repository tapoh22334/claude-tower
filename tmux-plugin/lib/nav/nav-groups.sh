#!/usr/bin/env bash
# shellcheck shell=bash
# nav-groups.sh - The list arranged by group (#239), switched with v.
#
# The arrays have one order of record: by project, as build_session_list
# makes it and the cache stores it. The group view is laid out from that
# order after every load and every edit, in this process, without a fork: the
# rebuild, the cache and the optimistic edits know nothing of it. While it is
# laid out (NAV_LAID_OUT) the order of record waits in CANON_*, and an edit
# goes through _on_canon: put the record back, edit it, lay it out again.
#
# Rows of the group view, and the ids that make the cursor and the keys work:
#   heading with a conductor     the conductor's session id: it IS that session
#   heading without one          grp:<gid>
#   heading "No group"           grp:-
#   project                      dir@<gid or ->:<path>

NAV_LIST_VIEW="project" # project | group: what v chose
NAV_LAID_OUT=0          # 1 while the arrays hold the group view
NAV_HAVE_GROUPS=0
# Rows already cut to the pane: cutting a long title takes milliseconds, and
# the view is laid out again at every refresh and edit.
declare -gA NAV_FIT_MEMO=()
NAV_FOOT_MSG="" # shown in place of the key list until the next key
declare -ga CANON_IDS=() CANON_DISPLAYS=() CANON_DIRS=() CANON_HEADERS=()
CANON_BROKEN_START=-1
# Per row of the group view: its group (- for none, "" for unrecoverable
# rows), and 1 on a heading.
declare -ga NAV_ROW_GROUP=() NAV_ROW_HEAD=()
# A row seated before its session exists: the group it is about to join.
declare -gA NAV_PENDING_GROUP=()

readonly NAV_C_GROUP=$'\033[1m'
readonly NAV_C_CONDUCTOR=$'\033[1;35m'
readonly ICON_CONDUCTOR="⚑"
# The key list once there are groups: v in place of t, which is in the help.
readonly NAV_GROUP_KEYS="j/k:nav ↵:open Tab:filter /:find f:jump a:add c:copy D:del v:view ?:help :cmd"

_row_is_group() { [[ "${1:-}" == grp:* ]]; }

# --- which view ------------------------------------------------------------------

_list_view_file() { echo "${TOWER_NAV_STATE_DIR:-/tmp/claude-tower}/list-view"; }

nav_list_view_restore() {
    local saved="" file
    file=$(_list_view_file)
    if [[ -r "$file" ]]; then read -r saved <"$file" || true; fi
    NAV_LIST_VIEW="project"
    if [[ "$saved" == group ]]; then NAV_LIST_VIEW="group"; fi
}

_list_view_set() {
    NAV_LIST_VIEW="$1"
    printf '%s\n' "$1" >"$(_list_view_file)" 2>/dev/null || true
}

# Lay the arrays, which hold the order of record, out for the chosen view.
# Called bare after every load, build and edit.
nav_apply_view() {
    NAV_LAID_OUT=0
    NAV_ROW_GROUP=()
    NAV_ROW_HEAD=()
    groups_load
    NAV_HAVE_GROUPS=$((${#TOWER_GROUP_IDS[@]} > 0))
    if ((!NAV_HAVE_GROUPS)); then
        # The last group is gone: a group made later must not flip the list
        # to a view nobody asked for just then.
        if [[ "$NAV_LIST_VIEW" == group ]]; then _list_view_set project; fi
        return 0
    fi
    if [[ "$NAV_LIST_VIEW" == group ]]; then _lay_out_groups; fi
    return 0
}

_canon_restore() {
    ((NAV_LAID_OUT)) || return 0
    SESSION_IDS=("${CANON_IDS[@]+"${CANON_IDS[@]}"}")
    SESSION_DISPLAYS=("${CANON_DISPLAYS[@]+"${CANON_DISPLAYS[@]}"}")
    SESSION_DIRS=("${CANON_DIRS[@]+"${CANON_DIRS[@]}"}")
    SESSION_HEADERS=("${CANON_HEADERS[@]+"${CANON_HEADERS[@]}"}")
    BROKEN_START=$CANON_BROKEN_START
    NAV_LAID_OUT=0
}

# Run an edit of the row arrays on the order of record.
_on_canon() {
    local rc=0 i
    _canon_restore
    "$@" || rc=$?
    nav_apply_view
    if [[ "$1" == _mark_session_creating ]]; then
        for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
            if [[ "${SESSION_IDS[$i]}" == "$2" ]]; then NAV_MARKED_INDEX=$i; fi
        done
    fi
    return "$rc"
}

# --- laying out -------------------------------------------------------------------

# Cells a row may take. The pane, not _content_width: its floor is wider than
# a narrow pane, and a heading must not wrap.
NAV_GROUP_W=80
_group_width_into() {
    _nav_term_size
    NAV_GROUP_W=$NAV_TERM_COLS
    if ((NAV_GROUP_W > NAV_MAX_WIDTH)); then NAV_GROUP_W=$NAV_MAX_WIDTH; fi
}

# Take a composed session row (_compose_row) apart: icon, badge column, label.
_split_row_into() {
    local s="$1" cells=0 esc
    if [[ "$s" == ' '* ]]; then NAV_ROW_ICON=" "; else NAV_ROW_ICON="${s%% *}"; fi
    s="${s:${#NAV_ROW_ICON}}"
    s="${s# }"
    NAV_ROW_BADGES=""
    if ((NAV_BADGE_W > 0)); then
        while [[ -n "$s" ]] && ((cells < NAV_BADGE_W + 1)); do
            if [[ "$s" == $'\033['* ]]; then
                esc="${s%%m*}m"
            else
                # ✦ and ⚙ are three characters under the C locale (Docker, CI).
                case "$s" in
                    ✦*) esc="✦" ;;
                    ⚙*) esc="⚙" ;;
                    *) esc="${s:0:1}" ;;
                esac
                cells=$((cells + 1))
            fi
            NAV_ROW_BADGES+="$esc"
            s="${s:${#esc}}"
        done
    fi
    NAV_ROW_LABEL="$s"
}

# _jump_fit, remembered.
_fit_memo() {
    local key="$2|$1"
    if [[ -z "${NAV_FIT_MEMO[$key]+x}" ]]; then
        if ((${#NAV_FIT_MEMO[@]} > 2000)); then NAV_FIT_MEMO=(); fi
        _jump_fit "$1" "$2"
        NAV_FIT_MEMO[$key]="$NAV_JUMP_FIT"
    fi
    NAV_JUMP_FIT="${NAV_FIT_MEMO[$key]}"
}

# A name as the frame needs it, into NAV_PLAIN: it is printed with %b.
_plain_set() { NAV_PLAIN="${1//\\/\\\\}"; }

# A session row with its indent, cut to the pane, into NAV_GROUP_ROW.
_group_session_row() {
    local indent="$1" budget badge=0
    _split_row_into "$2"
    if ((NAV_BADGE_W > 0)); then badge=$((NAV_BADGE_W + 1)); fi
    budget=$((NAV_GROUP_W - ${#indent} - 3 - badge))
    if ((budget < 4)); then budget=4; fi
    _fit_memo "$NAV_ROW_LABEL" "$budget"
    NAV_GROUP_ROW="${indent}${NAV_ROW_ICON} ${NAV_ROW_BADGES}${NAV_JUMP_FIT}"
}

# The heading of group $1, into NAV_GROUP_ROW. $2 is the width of the name
# column, $3 the conductor's row as composed ("" = no conductor), so that
# every ⚑ stands in one column and names are cut before conductors are.
# Of the conductor only the name is shown, not its title: the heading says
# whom to open. $4 = 1 when the group has other sessions.
_group_heading() {
    local gid="$1" col="$2" lead="$3" others="$4" name pad unsent="" budget
    name="${TOWER_GROUP_NAME[$gid]}"
    if [[ -z "$lead" ]]; then
        if ((!others)); then unsent=" ${NAV_C_DIM}(no sessions)${NAV_C_NORMAL}"; fi
        _truncate_display_set "$name" $((NAV_GROUP_W - 1 - (others ? 0 : 15)))
        _plain_set "$TRUNCATED"
        NAV_GROUP_ROW="${NAV_C_GROUP}${NAV_PLAIN}${NAV_C_NORMAL}${unsent:+ $unsent}"
        return 0
    fi
    _truncate_display_set "$name" "$col"
    _plain_set "$TRUNCATED"
    name="$NAV_PLAIN"
    _str_display_width_set "$TRUNCATED"
    printf -v pad '%*s' $((col > STR_DISPLAY_W ? col - STR_DISPLAY_W : 0)) ''
    group_unsent_set "$gid"
    if ((GROUP_UNSENT > 0)); then
        unsent=" [${GROUP_UNSENT}]"
        if ((NAV_GROUP_W >= 56)); then
            unsent=" [${GROUP_UNSENT} notice"
            if ((GROUP_UNSENT > 1)); then unsent+="s"; fi
            unsent+="]"
        fi
    fi
    _split_row_into "$lead"
    # "starting…" and the like are part of the label, in its own colours.
    # A profile mark ahead of the name is coloured too, but is not a state.
    local prof=""
    if [[ "$NAV_ROW_LABEL" == "${NAV_C_DIM}["*"] ${NAV_C_NORMAL}"* ]]; then
        prof="${NAV_ROW_LABEL%%"] ${NAV_C_NORMAL}"*}] ${NAV_C_NORMAL}"
        NAV_ROW_LABEL="${NAV_ROW_LABEL#"$prof"}"
    fi
    if [[ "$NAV_ROW_LABEL" != *$'\033'* ]]; then NAV_ROW_LABEL="${NAV_ROW_LABEL%% — *}"; fi
    NAV_ROW_LABEL="${prof}${NAV_ROW_LABEL}"
    # name, two spaces, ⚑, icon and conductor; the last cell stays free.
    budget=$((NAV_GROUP_W - col - 7 - ${#unsent}))
    if ((budget < 4)); then budget=4; fi
    _fit_memo "$NAV_ROW_LABEL" "$budget"
    NAV_GROUP_ROW="${NAV_C_GROUP}${name}${NAV_C_NORMAL}${pad}  ${NAV_C_CONDUCTOR}${ICON_CONDUCTOR}${NAV_C_NORMAL}"
    NAV_GROUP_ROW+=" ${NAV_ROW_ICON} ${NAV_JUMP_FIT}${NAV_C_DIM}${unsent}${NAV_C_NORMAL}"
}

_group_project_row() {
    local d="$1" name mark=""
    name="${d%/}"
    name="${name##*/}"
    if [[ -z "$d" ]]; then name="unknown"; elif [[ -z "$name" ]]; then name="/"; fi
    if [[ -n "$d" && ! -d "$d" ]]; then mark=" ${NAV_C_ERROR}${ICON_STATE_DEAD}${NAV_C_NORMAL}"; fi
    _truncate_display_set "$name" $((NAV_GROUP_W - 5))
    _plain_set "$TRUNCATED"
    NAV_GROUP_ROW="  ${NAV_C_EXTERNAL}${NAV_PLAIN}${NAV_C_NORMAL}${mark}"
    _same_name_place_into "$d" "${CANON_DIRS[@]+"${CANON_DIRS[@]}"}"
    [[ -n "$NAV_DIR_PLACE" ]] || return 0
    _str_display_width_set "$NAV_PLAIN"
    local room=$((NAV_GROUP_W - STR_DISPLAY_W - 6))
    if ((room < 2)); then return 0; fi
    _fit_place_into "$room"
    _plain_set "$TRUNCATED"
    NAV_GROUP_ROW+=" ${NAV_C_DIM}${NAV_PLAIN}${NAV_C_NORMAL}"
}

# Append one row to the arrays: id, display, dir, group, heading (1 or "").
_group_emit() {
    SESSION_IDS+=("$1")
    SESSION_DISPLAYS+=("$2")
    SESSION_DIRS+=("$3")
    SESSION_HEADERS+=("")
    NAV_ROW_GROUP+=("$4")
    NAV_ROW_HEAD+=("$5")
}

_lay_out_groups() {
    local i id gid live col=0 last lead row dir others
    local -A members=() lead_at=()
    CANON_IDS=("${SESSION_IDS[@]+"${SESSION_IDS[@]}"}")
    CANON_DISPLAYS=("${SESSION_DISPLAYS[@]+"${SESSION_DISPLAYS[@]}"}")
    CANON_DIRS=("${SESSION_DIRS[@]+"${SESSION_DIRS[@]}"}")
    CANON_HEADERS=("${SESSION_HEADERS[@]+"${SESSION_HEADERS[@]}"}")
    CANON_BROKEN_START=$BROKEN_START
    NAV_LAID_OUT=1
    _group_width_into

    live=${#CANON_IDS[@]}
    if ((BROKEN_START >= 0)); then live=$BROKEN_START; fi
    for ((i = 0; i < ${#CANON_IDS[@]}; i++)); do
        id="${CANON_IDS[$i]}"
        if _row_is_project "$id"; then continue; fi
        if ! group_of_set "$id"; then
            GROUP_OF="${NAV_PENDING_GROUP[$id]:--}"
            if [[ -z "${TOWER_GROUP_NAME[$GROUP_OF]+x}" ]]; then GROUP_OF="-"; fi
        fi
        if [[ "$GROUP_OF" != - && "${TOWER_GROUP_CONDUCTOR[$GROUP_OF]}" == "$id" ]]; then
            lead_at[$GROUP_OF]=$i
        elif ((i < live)); then
            members[$GROUP_OF]+=" $i"
        fi
    done
    for gid in "${TOWER_GROUP_IDS[@]}"; do
        _str_display_width_set "${TOWER_GROUP_NAME[$gid]}"
        if ((STR_DISPLAY_W > col)); then col=$STR_DISPLAY_W; fi
    done
    if ((col > NAV_GROUP_W * 2 / 5)); then col=$((NAV_GROUP_W * 2 / 5)); fi

    SESSION_IDS=()
    SESSION_DISPLAYS=()
    SESSION_DIRS=()
    SESSION_HEADERS=()
    for gid in "${TOWER_GROUP_IDS[@]}" -; do
        if [[ "$gid" == - ]]; then
            if [[ -z "${members[-]:-}" ]]; then continue; fi
            _group_emit "grp:-" "No group" "" - 1
        else
            id="grp:$gid"
            row=""
            dir=""
            i="${lead_at[$gid]:-}"
            if [[ -n "$i" ]]; then
                row="${CANON_DISPLAYS[$i]}"
                dir="${CANON_DIRS[$i]}"
                # An unrecoverable conductor cannot be opened: the heading
                # shows it, and its own row stays at the end of the list.
                if ((i < live)); then id="${CANON_IDS[$i]}"; fi
            elif [[ -n "${TOWER_GROUP_CONDUCTOR[$gid]}" ]]; then
                # Not in the list yet: the next rebuild brings it.
                load_metadata "${TOWER_GROUP_CONDUCTOR[$gid]}" 2>/dev/null || true
                _plain_set "${META_SESSION_NAME:-${TOWER_GROUP_CONDUCTOR[$gid]#tower_}}"
                _compose_badgeless "$NAV_PLAIN"
                row="$NAV_GROUP_ROW"
            fi
            others=0
            if [[ -n "${members[$gid]:-}" ]]; then others=1; fi
            _group_heading "$gid" "$col" "$row" "$others"
            _group_emit "$id" "$NAV_GROUP_ROW" "$dir" "$gid" 1
        fi
        last=$'\n'
        for i in ${members[$gid]:-}; do
            dir="${CANON_DIRS[$i]}"
            if [[ "$dir" != "$last" ]]; then
                _group_project_row "$dir"
                _group_emit "dir@${gid}:${dir}" "$NAV_GROUP_ROW" "$dir" "$gid" ""
                last="$dir"
            fi
            _group_session_row "    " "${CANON_DISPLAYS[$i]}"
            _group_emit "${CANON_IDS[$i]}" "$NAV_GROUP_ROW" "$dir" "$gid" ""
        done
    done
    if ((live < ${#CANON_IDS[@]})); then
        BROKEN_START=${#SESSION_IDS[@]}
        for ((i = live; i < ${#CANON_IDS[@]}; i++)); do
            _group_session_row "  " "${CANON_DISPLAYS[$i]}"
            _group_emit "${CANON_IDS[$i]}" "$NAV_GROUP_ROW" "${CANON_DIRS[$i]}" "" ""
        done
    fi
    return 0
}

# A row with no icon and no badges, as _split_row_into expects one.
_compose_badgeless() {
    local pad=""
    if ((NAV_BADGE_W > 0)); then printf -v pad '%*s' $((NAV_BADGE_W + 1)) ''; fi
    NAV_GROUP_ROW="  ${pad}${1}"
}

# --- drawing ----------------------------------------------------------------------

# First body line drawn; kept between frames so the list only scrolls when
# the cursor would leave it.
NAV_SCROLL_TOP=0

# Which of $1 body lines to draw in $2 rows (one more is kept for the counts),
# with the cursor on line $3; NAV_LINE_HEAD holds the line of each line's
# heading (-1 = none). Sets NAV_SCROLL_TOP and NAV_SCROLL_PIN: the heading of
# the first line drawn, when it has scrolled off, takes that line's place, so
# no row is ever seen without its group. Else -1. At the end of the list the
# window can reach one line past the last.
NAV_SCROLL_PIN=-1
declare -ga NAV_LINE_HEAD=()
_scroll_window() {
    local total="$1" shown="$2" cur="$3" top=$NAV_SCROLL_TOP
    if ((top > total - shown)); then top=$((total - shown)); fi
    if ((cur >= top + shown)); then top=$((cur - shown + 1)); fi
    if ((cur >= 0 && cur < top)); then top=$cur; fi
    if ((top < 0)); then top=0; fi
    NAV_SCROLL_PIN=-1
    # With one row there is only the cursor's.
    if ((shown > 1 && NAV_LINE_HEAD[top] >= 0 && NAV_LINE_HEAD[top] < top)); then
        # The cursor must not be on the row the heading takes.
        if ((cur == top)); then top=$((top - 1)); fi
        if ((NAV_LINE_HEAD[top] >= 0 && NAV_LINE_HEAD[top] < top)); then
            if ((NAV_LINE_HEAD[top + 1] == top + 1)); then
                # The next line is a heading: the one kept here would have
                # none of its rows below it and look empty. Start there.
                top=$((top + 1))
            else
                NAV_SCROLL_PIN=${NAV_LINE_HEAD[$top]}
            fi
        fi
    fi
    NAV_SCROLL_TOP=$top
}

# The view's name after the tabs, which already take NAV_TAB_BAR_W cells of a
# $1-column pane. Appends to NAV_TAB_BAR.
# shellcheck disable=SC2153 # set by _nav_tab_bar
_nav_view_note() {
    if ((!NAV_LAID_OUT || $1 < 47 || NAV_TAB_BAR_W + 12 > $1)); then return 0; fi
    NAV_TAB_BAR+="   ${NAV_C_DIM}by group${NAV_C_NORMAL}"
}

# --- keys -------------------------------------------------------------------------

# The row now standing for the id $1, which is no longer listed: a heading
# whose conductor changed, a project whose view changed. Into NAV_ALIAS.
nav_row_alias() {
    local id="$1" gid="" dir i
    NAV_ALIAS=""
    if _row_is_group "$id"; then
        gid="${id#grp:}"
        for ((i = 0; i < ${#NAV_ROW_GROUP[@]}; i++)); do
            if [[ -n "${NAV_ROW_HEAD[$i]}" && "${NAV_ROW_GROUP[$i]}" == "$gid" ]]; then
                NAV_ALIAS="${SESSION_IDS[$i]}"
                return 0
            fi
        done
    elif _row_is_project "$id"; then
        dir=$(_row_project_dir "$id")
        for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
            if [[ "${SESSION_DIRS[$i]}" == "$dir" ]] && _row_is_project "${SESSION_IDS[$i]}"; then
                NAV_ALIAS="${SESSION_IDS[$i]}"
                return 0
            fi
        done
    fi
    return 1
}

# v. The cursor stays on its session; a second v with no move in between goes
# back to the row the first was pressed on. $1 = current index; the new one
# is left in NAV_NEW_INDEX.
NAV_VIEW_FROM="" NAV_VIEW_TO=""
nav_view_toggle() {
    local index="$1" from="${SESSION_IDS[$1]:-}" want i
    NAV_NEW_INDEX=$index
    groups_load
    if ((${#TOWER_GROUP_IDS[@]} == 0)); then
        NAV_FOOT_MSG="No groups yet — in a shell: tower group new NAME --conductor SESSION"
        return 0
    fi
    want="$from"
    if [[ -n "$NAV_VIEW_TO" && "$from" == "$NAV_VIEW_TO" ]]; then
        want="$NAV_VIEW_FROM"
    elif _row_is_group "$from"; then
        # Its first session, before the headings go away.
        want=""
        for ((i = index + 1; i < ${#SESSION_IDS[@]}; i++)); do
            if [[ -n "${NAV_ROW_HEAD[$i]}" || -z "${NAV_ROW_GROUP[$i]}" ]]; then break; fi
            if ! _row_is_project "${SESSION_IDS[$i]}"; then
                want="${SESSION_IDS[$i]}"
                break
            fi
        done
    fi
    if [[ "$NAV_LIST_VIEW" == group ]]; then _list_view_set project; else _list_view_set group; fi
    _canon_restore
    nav_apply_view
    NAV_SCROLL_TOP=0
    if [[ -n "$want" ]] && ! _session_listed "$want"; then
        if nav_row_alias "$want"; then want="$NAV_ALIAS"; else want=""; fi
    fi
    if [[ -z "$want" ]]; then want="${SESSION_IDS[0]:-}"; fi
    NAV_VIEW_FROM="$from"
    NAV_VIEW_TO="$want"
    if [[ "$want" != "$from" ]]; then
        set_nav_selected "$want"
        signal_view_update_async
    fi
    NAV_NEW_INDEX=$(get_selection_index)
}

# The arguments that put a session started from row $1 in that row's group,
# into NAV_GROUP_ARGS. Empty in the project view.
declare -ga NAV_GROUP_ARGS=()
_row_group_args() {
    NAV_GROUP_ARGS=()
    ((NAV_LAID_OUT)) || return 0
    local gid="${NAV_ROW_GROUP[${1:-0}]:--}"
    if [[ "$gid" == - ]]; then NAV_GROUP_ARGS=(--no-group); else NAV_GROUP_ARGS=(--group "$gid"); fi
}

# Keys on a heading that is not a session. $1 key, $2 row id, $3 index.
# Returns 0 when the key was consumed (NAV_NEW_INDEX holds the cursor).
handle_group_key() {
    local key="$1" gid="${2#grp:}" name
    NAV_NEW_INDEX="$3"
    case "$key" in '' | c | r | D) ;; *) return 1 ;; esac
    if [[ "$gid" == - ]]; then
        NAV_FOOT_MSG="\"No group\" is not a session — j/k to one below it"
        return 0
    fi
    _plain_set "${TOWER_GROUP_NAME[$gid]:-}"
    name="$NAV_PLAIN"
    if [[ "$key" == D ]]; then
        remove_group_row "$gid" "$3"
    elif [[ -n "${TOWER_GROUP_CONDUCTOR[$gid]:-}" ]]; then
        NAV_FOOT_MSG="The conductor of \"$name\" cannot be opened: tower group conductor \"$name\" --session NAME"
    else
        NAV_FOOT_MSG="\"$name\" has no conductor: tower group conductor \"$name\" --session NAME"
    fi
    return 0
}

# D on the heading of group $1 at row $2: remove the group, only when it has
# no session.
remove_group_row() {
    local gid="$1" index="$2" confirm="" top err
    groups_load
    group_members_set "$gid"
    if ((${#GROUP_MEMBERS[@]} > 0)); then
        NAV_FOOT_MSG="${#GROUP_MEMBERS[@]} session(s) in this group — first D on each, or: tower group leave --session NAME"
        return 0
    fi
    top=$(($(_term_lines) - 5))
    printf '\033[%d;1H\033[J' $((top > 0 ? top + 1 : 1))
    echo -e "${NAV_C_HEADER}┌─ Remove Group ──────────┐${NAV_C_NORMAL}"
    printf '│ Group: %s%s%s\n' "$NAV_C_ACCENT" "${TOWER_GROUP_NAME[$gid]:-$gid}" "$NAV_C_NORMAL"
    echo -e "│ ${NAV_C_DIM}(it has no sessions)${NAV_C_NORMAL}"
    printf "│ Remove? [y/n]: "
    if read -rsn1 -t 10 confirm && [[ "$confirm" == [yY] ]]; then
        if err=$(TOWER_QUIET_ERRORS=1 group_remove "$gid" 2>&1); then
            _canon_restore
            nav_apply_view
            if ((index >= ${#SESSION_IDS[@]})); then index=$((${#SESSION_IDS[@]} - 1)); fi
            if ((index < 0)); then index=0; fi
            set_nav_selected "${SESSION_IDS[$index]:-}"
            signal_view_update_async
            NAV_NEW_INDEX=$index
        else
            _strip_ansi_into "$err"
            _plain_set "$NAV_STRIPPED"
            NAV_FOOT_MSG="✗ ${NAV_PLAIN}"
        fi
    fi
    _return_from_subflow
    return 0
}
