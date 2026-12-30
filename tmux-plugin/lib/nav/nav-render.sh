#!/usr/bin/env bash
# shellcheck shell=bash
# nav-render.sh - Turning the session arrays into the text on screen.
#
# Owns the colors, the width budget, row/header composition and the two
# full-screen draws (render_list, show_help). Nothing here decides *what*
# sessions exist; it only decides how they look.

# ============================================================================
# Configuration
# ============================================================================

# Spinner cadence: while idle the loop wakes every TICK_INTERVAL to advance
# the busy spinner (a pure string-substitution redraw); the session list
# itself is only rebuilt every TICKS_PER_REFRESH ticks (= 2s, the old
# REFRESH_INTERVAL).
readonly TICK_INTERVAL=0.25
readonly TICKS_PER_REFRESH=8
readonly -a SPINNER_FRAMES=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧')
# Placeholder embedded in busy rows at build time, replaced with the current
# frame at render time so the spinner turns without rebuilding the list.
readonly SPIN_PLACEHOLDER='@@SPIN@@'
SPIN_TICK=0

# Colors for navigator (using $'...' syntax for actual escape sequences)
readonly NAV_C_HEADER=$'\033[1;36m'
readonly NAV_C_SELECTED=$'\033[7m' # Reverse video
readonly NAV_C_NORMAL=$'\033[0m'
readonly NAV_C_DIM=$'\033[2m'
readonly NAV_C_ACCENT=$'\033[1;32m'  # Green bold - for highlights
readonly NAV_C_ERROR=$'\033[1;31m'   # Red bold - for errors
readonly NAV_C_ACTIVE=$'\033[32m'    # Green - active sessions
readonly NAV_C_DORMANT=$'\033[90m'   # Gray - dormant sessions

readonly NAV_C_EXTERNAL=$'\033[36m'  # Cyan - running outside Tower
readonly NAV_C_DONE=$'\033[1;33m'     # Yellow bold - done, summary not yet read (#186)

# Rows and headers render inside this many cells, so a wide terminal does
# not stretch a one-line title across the whole screen. Overridable.
readonly NAV_MAX_WIDTH="${TOWER_LIST_MAX_WIDTH:-80}"
# Floor so a narrow pane still leaves room for a readable label; below this
# the content simply overflows the pane rather than collapsing to nothing.
readonly NAV_MIN_WIDTH="${TOWER_LIST_MIN_WIDTH:-50}"

# The key list in the footer; NAV_GROUP_KEYS once there are groups.
readonly NAV_KEYS="j/k:nav ↵:open Tab:filter /:find f:jump a:add c:copy D:del t:tile ?:help :cmd"

# Terminal geometry, in one place.
#
# tput needs a controlling terminal. Without one it answers from $TERM, or not
# at all, and the answer changes between runs — which made rendering tests
# nondeterministic: the same file reported 13, 14, 15 and 16 of a declared 17
# tests across four consecutive runs, tests vanishing rather than failing.
# TOWER_TERM_COLS / TOWER_TERM_LINES let a caller state the size instead of
# asking, which is what the test helper does. Production leaves them unset and
# gets tput as before.
# Effective content width: the terminal, clamped to [MIN, MAX].
# _term_cols/_term_lines live in common.sh — every view needs them.
#
# Cached per pass. Every row asks for this two or three times (label budget,
# row composition, group rule), and each miss forks tput. The terminal cannot
# resize midway through one rebuild, so one reading per pass is enough;
# _reset_width_cache drops it when a new pass starts or the frame redraws.
_NAV_WIDTH_CACHE=""
_reset_width_cache() { _NAV_WIDTH_CACHE=""; }
# _content_width into NAV_CONTENT_W, forking only when the width is not
# cached yet (build_session_list caches it at its start). Call it bare.
_content_width_into() {
    if [[ -n "$_NAV_WIDTH_CACHE" ]]; then
        NAV_CONTENT_W=$_NAV_WIDTH_CACHE
    else
        NAV_CONTENT_W=$(_content_width)
        _NAV_WIDTH_CACHE=$NAV_CONTENT_W
    fi
}
_content_width() {
    if [[ -n "$_NAV_WIDTH_CACHE" ]]; then
        echo "$_NAV_WIDTH_CACHE"
        return 0
    fi
    local w
    w=$(_term_cols)
    ((w > NAV_MAX_WIDTH)) && w=$NAV_MAX_WIDTH
    ((w < NAV_MIN_WIDTH)) && w=$NAV_MIN_WIDTH
    _NAV_WIDTH_CACHE="$w"
    echo "$w"
}

# The terminal size for the frame, in NAV_TERM_COLS / NAV_TERM_LINES.
#
# render_list used to ask tput for both on every frame, and tput ed besides:
# three forks per j/k, the largest part of the 45-70 ms a key cost on a loaded
# machine (#205). The size is read once and kept until a SIGWINCH (trapped in
# main_loop) or a sub-flow (_return_from_subflow) marks it stale, and every
# refresh tick re-reads it as a backstop. TOWER_TERM_COLS / TOWER_TERM_LINES,
# when set, win as they do in _term_cols / _term_lines.
NAV_TERM_COLS=""
NAV_TERM_LINES=""
_NAV_TERM_STALE=1
_nav_term_size_stale() { _NAV_TERM_STALE=1; }
_nav_term_size() {
    if ((_NAV_TERM_STALE)) || [[ -z "$NAV_TERM_COLS" || -z "$NAV_TERM_LINES" ]]; then
        _NAV_TERM_STALE=0
        NAV_TERM_COLS=""
        NAV_TERM_LINES=""
        [[ -n "${TOWER_TERM_COLS:-}" ]] || NAV_TERM_COLS=$(_term_cols)
        [[ -n "${TOWER_TERM_LINES:-}" ]] || NAV_TERM_LINES=$(_term_lines)
    fi
    [[ -z "${TOWER_TERM_COLS:-}" ]] || NAV_TERM_COLS="$TOWER_TERM_COLS"
    [[ -z "${TOWER_TERM_LINES:-}" ]] || NAV_TERM_LINES="$TOWER_TERM_LINES"
    return 0
}

# Width of the badge column (✦N agents, ⚙N shells) right after the state
# icon: the widest badge in the list, 0 when no row has one. Set by
# build_session_list and carried in the cache, so a row composed later (a
# starting or deleting row) lines up with the rest.
NAV_BADGE_W=0

# Cells a badge string takes on screen, in NAV_BADGE_CELLS (no fork: the
# build calls it per row). Measured by hand, not by str_display_width: that
# counts every 3-byte glyph as two cells, while tmux draws ✦ and ⚙ in one,
# and an over-count here would push the titles of the rows with fewer
# glyphs one cell right.
NAV_BADGE_CELLS=0
_badge_cells() {
    local LC_ALL=C p
    _strip_ansi_into "$1"
    p="${NAV_STRIPPED//✦/x}"
    p="${p//⚙/x}"
    NAV_BADGE_CELLS=${#p}
}

# Compose a list row: "<icon> <badges> <label>", the badges padded to
# NAV_BADGE_W so every title starts in the same column. With no badge
# column the row is "<icon> <label>". The renderer adds the 2-space indent.
# $1 icon (may contain ANSI, or the spinner placeholder drawn as one cell),
# $2 label, $3 badges (may contain ANSI).
_compose_row() {
    local icon="$1" label="$2" badges="$3"
    local width icon_plain icon_w left col="" pad=""
    # Bare calls and setters: the build composes every row with this.
    _content_width >/dev/null
    width="$_NAV_WIDTH_CACHE"

    # Measured, not assumed: some state glyphs (●, ◇) are two cells wide.
    _strip_ansi_into "$icon"
    icon_plain="${NAV_STRIPPED//$SPIN_PLACEHOLDER/x}"
    _str_display_width_set "$icon_plain"
    icon_w="$STR_DISPLAY_W"
    left=$((2 + icon_w + 1))

    if ((NAV_BADGE_W > 0)); then
        _badge_cells "$badges"
        ((NAV_BADGE_CELLS < NAV_BADGE_W)) && printf -v pad '%*s' $((NAV_BADGE_W - NAV_BADGE_CELLS)) ''
        col="${badges}${pad} "
        left=$((left + NAV_BADGE_W + 1))
    fi

    # Hard cap the label to the row budget. _session_label already sizes to
    # this, but defend the invariant here too so no caller overflows the row.
    # One cell more stays free: the renderer pads the selected row with a
    # trailing space, and a row one cell too wide wraps and scrolls the frame.
    local budget=$((width - left - 1))
    ((budget < 10)) && budget=10
    # Colour codes take no cells but are counted by the cut below.
    if [[ "$label" == *$'\033'* ]]; then
        _strip_ansi_into "$label"
        budget=$((budget + ${#label} - ${#NAV_STRIPPED}))
    fi
    _truncate_display_set "$label" "$budget"

    printf '%s %s%s\n' "$icon" "$col" "$TRUNCATED"
}

# Strip ANSI CSI sequences (color, cursor) so display width can be measured.
# Filter form, kept for callers that pipe into it.
strip_ansi_seq() {
    sed -E $'s/\033\\[[0-9;?]*[a-zA-Z]//g'
}

# Same thing for a single string, without the sed. Every row composed calls
# this twice, and `$(printf ... | strip_ansi_seq)` costs a subshell plus a
# fork+exec each time — measurable once the list is more than a few rows.
_strip_ansi_str() {
    _strip_ansi_into "$1"
    printf '%s' "$NAV_STRIPPED"
}

# The same, leaving the result in NAV_STRIPPED so a caller that runs per row
# per frame (the search) does not pay a $(...) fork for each one.
NAV_STRIPPED=""
_strip_ansi_into() {
    local s="$1" out="" rest
    while [[ "$s" == *$'\033['* ]]; do
        out+="${s%%$'\033['*}"
        rest="${s#*$'\033['}"
        # A CSI sequence ends at its first letter; drop through it.
        while [[ -n "$rest" && "$rest" != [a-zA-Z]* ]]; do rest="${rest:1}"; done
        s="${rest:1}"
    done
    NAV_STRIPPED="$out$s"
}

# Where project dir $1 is, when another of the dirs $2... has the same name:
# its parent directory, home as ~, into NAV_DIR_PLACE ("" when the name is
# unique). Two clones of one repository (~/compute, ~/working/compute) are two
# projects, and with the name alone their rows look like one listed twice.
NAV_DIR_PLACE=""
_same_name_place_into() {
    local d="${1%/}" other name
    NAV_DIR_PLACE=""
    name="${d##*/}"
    [[ -n "$name" ]] || return 0
    shift
    for other in "$@"; do
        other="${other%/}"
        [[ "${other##*/}" == "$name" && "$other" != "$d" ]] || continue
        NAV_DIR_PLACE="${d%/*}"
        if [[ -z "$NAV_DIR_PLACE" ]]; then
            NAV_DIR_PLACE="/"
        elif [[ "$NAV_DIR_PLACE" == "$HOME" || "$NAV_DIR_PLACE" == "$HOME"/* ]]; then
            NAV_DIR_PLACE="~${NAV_DIR_PLACE#"$HOME"}"
        fi
        return 0
    done
}

# Cut NAV_DIR_PLACE to $1 cells into TRUNCATED, from the front and by whole
# directories (…/client-a): the end is what differs between two long places.
_fit_place_into() {
    local p="$NAV_DIR_PLACE" cut=0
    _str_display_width_set "$p"
    while ((STR_DISPLAY_W > $1)) && [[ "$p" == */* ]]; do
        p="${p#*/}"
        cut=1
        _str_display_width_set "…/$p"
    done
    if ((cut)); then p="…/$p"; fi
    _truncate_display_set "$p" "$1"
}

# The group header row text for project dir $1 with $2 unmanaged claude
# processes. $3... are the listed project dirs, for telling same-named ones
# apart (_same_name_place_into). The project name is the one thing that must
# be findable at a glance, so it gets the strongest treatment on screen: bold cyan against dim
# rows, with a rule running out to the capped content width (not the raw
# terminal, so a wide screen doesn't draw a rule clear across the display).
_compose_group_header() {
    local d="$1" extern="${2:-0}"
    local dname header rule_w
    # basename without the fork. Strip a trailing slash, then everything up
    # to the last one; "/" has nothing left, so keep it as itself.
    dname="${d:-unknown}"
    dname="${dname%/}"
    dname="${dname##*/}"
    [[ -z "$dname" ]] && dname="/"
    header="${NAV_C_HEADER}${dname}${NAV_C_NORMAL}"
    local gone=0
    if [[ -n "$d" && ! -d "$d" ]]; then
        # The directory is gone (a removed worktree, a moved repo): say so,
        # and leave the removal to the user (D, or tower project rm).
        gone=1
        header+=" ${NAV_C_ERROR}${ICON_STATE_DEAD}${NAV_C_NORMAL}"
    fi
    if ((extern > 0)); then
        # Live claude processes here that Tower doesn't manage
        # (forks / sessions started in plain terminals).
        header+=" ${NAV_C_EXTERNAL}⚡${extern}${NAV_C_NORMAL}"
    fi
    # Both widths without a fork: this runs once per project per rebuild.
    _content_width_into
    _str_display_width_set "$dname"
    rule_w=$((NAV_CONTENT_W - STR_DISPLAY_W - 4))
    if ((extern > 0)); then rule_w=$((rule_w - 3)); fi
    if ((gone)); then rule_w=$((rule_w - 2)); fi
    _same_name_place_into "$d" "${@:3}"
    # Out of the rule's cells, so the row stays as wide as the others.
    if [[ -n "$NAV_DIR_PLACE" ]] && ((rule_w > 2)); then
        _fit_place_into $((rule_w - 1))
        header+=" ${NAV_C_DIM}${TRUNCATED}${NAV_C_NORMAL}"
        _str_display_width_set "$TRUNCATED"
        rule_w=$((rule_w - STR_DISPLAY_W - 1))
    fi
    if ((rule_w > 0)); then
        local rule="" k
        for ((k = 0; k < rule_w; k++)); do rule+="─"; done
        header+=" ${NAV_C_DIM}${rule}${NAV_C_NORMAL}"
    fi
    printf '%s' "$header"
}

# Rendering
# ============================================================================

# Screen rows line $1 (may contain ANSI) takes in a $2-column terminal.
_wrapped_rows() {
    _wrapped_rows_into "$@"
    echo "$NAV_WRAPPED_ROWS"
}

# The same into NAV_WRAPPED_ROWS, remembered per (line, width): the frame
# measures its footer on every draw, and measuring costs a fork (#205). The
# footer is one of a handful of fixed strings, so the memo stays small; it is
# dropped wholesale if it ever grows.
NAV_WRAPPED_ROWS=1
declare -gA _NAV_WRAP_MEMO=()
_wrapped_rows_into() {
    local cols="${2:-80}" w key
    ((cols < 1)) && cols=1
    key="$cols:$1"
    if [[ -n "${_NAV_WRAP_MEMO[$key]:-}" ]]; then
        NAV_WRAPPED_ROWS="${_NAV_WRAP_MEMO[$key]}"
        return 0
    fi
    _strip_ansi_into "$1"
    w=$(str_display_width "$NAV_STRIPPED")
    if ((w <= cols)); then
        NAV_WRAPPED_ROWS=1
    else
        NAV_WRAPPED_ROWS=$(((w + cols - 1) / cols))
    fi
    ((${#_NAV_WRAP_MEMO[@]} > 64)) && _NAV_WRAP_MEMO=()
    _NAV_WRAP_MEMO[$key]="$NAV_WRAPPED_ROWS"
}

# Render session list (double-buffered to prevent flicker)
# The last frame render_list drew, for a tick that only turns the spinner
# (#226). Composing a frame is ~10 ms of bash over every row; the loop did it
# four times a second while only one glyph changed. NAV_SPIN_ONLY is set by
# the loop for exactly that tick and cleared by the next render_list, so
# every other caller (keys, refreshes, sub-flows) composes a fresh frame.
NAV_SPIN_ONLY=0
_NAV_FRAME_OUT=""
_NAV_FRAME_GLYPH=""
_NAV_FRAME_KEY=""

# Everything a frame is drawn from, besides the spinner. A tick reuses the
# last frame only when this is what it was then, so a list swapped in or a
# focus/size/tab/search change between ticks still gets a fresh frame.
# Known limit: the glyph is swapped wherever it occurs, so a title that
# itself contains one of the braille spinner glyphs turns with it.
_render_key_into() {
    nav_focus_into
    NAV_RENDER_KEY="$1|$NAV_FOCUS|${NAV_TERM_COLS:-}|${NAV_TERM_LINES:-}|${TOWER_TERM_COLS:-}|${TOWER_TERM_LINES:-}"
    NAV_RENDER_KEY+="|${NAV_TAB_INDEX:-}|${NAV_TAB_PARKED:-}|${NAV_TABS_READY:-}|${BROKEN_START:-}"
    NAV_RENDER_KEY+="|${NAV_LAID_OUT:-}|${NAV_HAVE_GROUPS:-}|${NAV_FOOT_MSG:-}"
    NAV_RENDER_KEY+="|${NAV_SEARCH_QUERY:-}|${NAV_SEARCH_MSG:-}|${NAV_JUMP_ACTIVE:-}"
    NAV_RENDER_KEY+="|${NAV_QUICK_CMD_STATUS:-}|${NAV_QUICK_CMD_RUNNING:-}"
    NAV_RENDER_KEY+="|${SESSION_IDS[*]+${SESSION_IDS[*]}}|${SESSION_DISPLAYS[*]+${SESSION_DISPLAYS[*]}}"
    NAV_RENDER_KEY+="|${SESSION_HEADERS[*]+${SESSION_HEADERS[*]}}|${SESSION_TAB[*]+${SESSION_TAB[*]}}"
}

render_list() {
    local selected_index="$1"
    local term_height
    local glyph="${SPINNER_FRAMES[$((SPIN_TICK % ${#SPINNER_FRAMES[@]}))]}"
    if ((NAV_SPIN_ONLY)) && [[ -n "$_NAV_FRAME_OUT" ]] && ! ((_NAV_TERM_STALE)); then
        NAV_SPIN_ONLY=0
        _render_key_into "$selected_index"
        if [[ "$NAV_RENDER_KEY" == "$_NAV_FRAME_KEY" ]]; then
            # Nothing on screen turns: the frame is the one already drawn.
            [[ "$_NAV_FRAME_OUT" == *"$_NAV_FRAME_GLYPH"* ]] || return 0
            _NAV_FRAME_OUT="${_NAV_FRAME_OUT//"$_NAV_FRAME_GLYPH"/$glyph}"
            _NAV_FRAME_GLYPH="$glyph"
            printf '\033[?25l\033[H%b%s' "$_NAV_FRAME_OUT" $'\033[J'
            return 0
        fi
    fi
    NAV_SPIN_ONLY=0
    # Re-read the terminal size every frame, and drop the cached width with
    # it, so a resize is picked up on the next redraw rather than at the next
    # rebuild (which can be seconds away).
    _reset_width_cache
    _nav_term_size
    term_height=$NAV_TERM_LINES

    # Build output in variable first (double buffering)
    local output=""

    # Get current focus state. Read once, with everything else the frame is
    # drawn from, into the key a later spinner-only tick compares against.
    local focus frame_key
    _render_key_into "$selected_index"
    frame_key=$NAV_RENDER_KEY
    focus=$NAV_FOCUS

    # Focus indicator
    local focus_indicator=""
    if [[ "$focus" == "list" ]]; then
        focus_indicator="${NAV_C_ACCENT}[ACTIVE]${NAV_C_NORMAL}"
    else
        focus_indicator="${NAV_C_DIM}[─────]${NAV_C_NORMAL}"
    fi

    # Every line ends with \033[K (clear-to-end-of-line) before the newline.
    # Without it, a row left over from a longer previous render (e.g. the
    # multi-line help screen) keeps its old trailing characters when this
    # frame's line is shorter or blank — writing "\n" alone only moves the
    # cursor down, it does not erase what was already on that row. The
    # trailing `tput ed` below only clears rows *after* the last line we
    # print, so it can't fix a stale row sitting in the middle of the screen.
    local eol=$'\033[K'

    # Header with focus indicator
    # The search note sits on the header line: the footer has no room left
    # beside the key list, and the header is where the eye returns anyway.
    # The new-session profile note ("new: <name>", #264) is dropped rather
    # than wrapped when the pane is too narrow for it.
    local search_note="" header_line footer_line new_note="" new_note_w=0
    if _search_status "$selected_index"; then
        search_note="  ${NAV_C_ACCENT}${NAV_SEARCH_STATUS}${NAV_C_NORMAL}"
    fi
    profile_default_set
    if [[ "$PROFILE_DEFAULT" != "$PROFILE_CLAUDE" ]]; then
        new_note="  ${NAV_C_DIM}new: ${PROFILE_DEFAULT}${NAV_C_NORMAL}"
        new_note_w=$((7 + ${#PROFILE_DEFAULT}))
    fi
    # The quick command's status mark at the right end (#147). The width is
    # the pane's, capped like the list (not _content_width: its 50-cell floor
    # is wider than a narrow list pane, and the header wrapped there). The
    # header's own cells are counted here rather than with ${#}: the C locale
    # (Docker, CI) counts "─" as three, and str_display_width counts it, ⠋,
    # ✓ and ✗ as two, while tmux draws each in one cell. With a search note
    # (free text, possibly wide) the mark just follows it.
    local cols header_rows="" base_w=17 search_w=0 mark="" mark_w=0 minpad=0
    cols=$NAV_TERM_COLS
    [[ "$focus" != list ]] && base_w=16 # "Sessions " + "[─────]"
    if [[ -n "$search_note" ]]; then
        _strip_ansi_into "$search_note"
        _str_display_width_set "$NAV_STRIPPED"
        search_w=$STR_DISPLAY_W
    fi
    if _quick_cmd_mark "${SPINNER_FRAMES[$((SPIN_TICK % ${#SPINNER_FRAMES[@]}))]}"; then
        mark="$NAV_QUICK_CMD_MARK"
        mark_w=$NAV_QUICK_CMD_MARK_W
        minpad=2
        [[ -z "$search_note" ]] && minpad=1
    fi
    # The note stays only when the whole header still fits on one row.
    if [[ -n "$new_note" ]] && ((base_w + new_note_w + search_w + minpad + mark_w > cols)); then
        new_note=""
        new_note_w=0
    fi
    header_line="${NAV_C_HEADER}Sessions${NAV_C_NORMAL} ${focus_indicator}${new_note}${search_note}"
    if [[ -n "$mark" ]]; then
        local width=$cols pad=2
        ((width > NAV_MAX_WIDTH)) && width=$NAV_MAX_WIDTH
        if [[ -z "$search_note" ]]; then
            pad=$((width - 1 - base_w - new_note_w - mark_w))
            ((pad < 1)) && pad=1
        fi
        printf -v pad '%*s' "$pad" ''
        header_line+="${pad}${mark}"
        ((base_w + new_note_w + search_w + pad + mark_w <= cols)) && header_rows=1
    elif [[ -z "$search_note" ]]; then
        ((base_w + new_note_w <= cols)) && header_rows=1
    fi

    # Footer with keybindings (compact). While `/` is open the footer is the
    # prompt line, as in vim.
    if _search_footer; then
        footer_line="${NAV_C_ACCENT}${NAV_SEARCH_FOOTER}${NAV_C_NORMAL}"
    elif _quick_cmd_footer; then
        footer_line="${NAV_C_ACCENT}${NAV_QUICK_CMD_FOOTER}${NAV_C_NORMAL}"
    elif _newp_footer; then
        footer_line="${NAV_C_ACCENT}${NAV_NEWP_FOOTER}${NAV_C_NORMAL}"
    elif _profile_pick_footer; then
        footer_line="${NAV_C_ACCENT}${NAV_PROFILE_FOOTER}${NAV_C_NORMAL}"
    elif [[ -n "${NAV_JUMP_ACTIVE:-}" ]]; then
        footer_line="${NAV_C_ACCENT}jump: type the two letters shown  Esc:cancel${NAV_C_NORMAL}"
    elif [[ -n "${NAV_FOOT_MSG:-}" ]]; then
        footer_line="$NAV_FOOT_MSG"
    elif ((NAV_HAVE_GROUPS)); then
        footer_line="${NAV_C_DIM}${NAV_GROUP_KEYS}${NAV_C_NORMAL}"
    else
        footer_line="${NAV_C_DIM}${NAV_KEYS}${NAV_C_NORMAL}"
    fi

    # Row budget for the body (session rows + group headers + separator).
    # Reserve the header and footer at the rows they really take: the list
    # pane is usually narrower than the 78-cell key list, so the footer wraps,
    # and a long search note can wrap the header. If the frame is even one
    # line taller than the terminal, every redraw scrolls the screen — the
    # header (and the search note on it) scrolls off and the refresh loop
    # turns into an endless upward crawl.
    local max_lines footer_rows
    if [[ -z "$header_rows" ]]; then
        _wrapped_rows_into "$header_line" "$cols"
        header_rows=$NAV_WRAPPED_ROWS
    fi
    _wrapped_rows_into "$footer_line" "$cols"
    footer_rows=$NAV_WRAPPED_ROWS
    if [[ "$footer_line" != *j/k:nav* ]]; then
        # A one-line message must not move the rows: the blank lines between
        # groups would come and go with it, and a list scrolled to its end
        # would shift by a row.
        if ((NAV_HAVE_GROUPS)); then
            _wrapped_rows_into "$NAV_GROUP_KEYS" "$cols"
        else
            _wrapped_rows_into "$NAV_KEYS" "$cols"
        fi
        if ((NAV_WRAPPED_ROWS > footer_rows)); then footer_rows=$NAV_WRAPPED_ROWS; fi
    fi
    max_lines=$((term_height - 2 - header_rows - footer_rows))
    [[ $max_lines -lt 1 ]] && max_lines=1

    # The second line is the tab bar (#213); it was a blank spacer before,
    # so the height budget is unchanged.
    _nav_tab_visibility "$selected_index"
    _nav_tab_bar "$cols"
    _nav_view_note "$cols"
    output+="${header_line}${eol}\n"
    output+="${NAV_TAB_BAR}${eol}\n"

    if [[ ${#SESSION_IDS[@]} -eq 0 ]]; then
        output+="${NAV_C_DIM}(no sessions)${NAV_C_NORMAL}${eol}\n"
    elif ((NAV_VISIBLE_ROWS == 0 && !NAV_TABS_READY)); then
        output+="${NAV_C_DIM}(loading… the tabs fill in within seconds)${NAV_C_NORMAL}${eol}\n"
    elif ((NAV_VISIBLE_ROWS == 0)); then
        output+="${NAV_C_DIM}(nothing here — Tab for the next tab)${NAV_C_NORMAL}${eol}\n"
    else
        # Compose body lines first (group headers, separator, session rows)
        # so the height budget and the hidden counts stay exact with headers in
        # the mix. body_idx maps each line to its session index (-1 = not
        # a session row).
        local spin_frame="${SPINNER_FRAMES[$((SPIN_TICK % ${#SPINNER_FRAMES[@]}))]}"
        local -a body_lines=() body_idx=()
        local i display row jump="${NAV_JUMP_ACTIVE:-}" jump_budget=0
        [[ -z "$jump" ]] || jump_budget=$(($(_content_width) - 3))
        local broken_rule="" cur_line=-1 gaps=0
        if [[ -n "$jump" ]] && ((NAV_LAID_OUT)); then jump_budget=$((NAV_GROUP_W - 4)); fi
        for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
            # A row the current tab filters out is not drawn at all; the
            # rule above the broken rows goes with the first one shown.
            ((NAV_VISIBLE[i])) || continue
            if [[ $BROKEN_START -ge 0 && $i -ge $BROKEN_START && -z "$broken_rule" ]]; then
                broken_rule=1
                body_lines+=("${NAV_C_DIM}── unrecoverable ──${NAV_C_NORMAL}")
                body_idx+=(-1)
            fi
            if [[ -n "${SESSION_HEADERS[$i]:-}" ]]; then
                body_lines+=("${SESSION_HEADERS[$i]}")
                body_idx+=(-1)
            fi
            display="${SESSION_DISPLAYS[$i]//$SPIN_PLACEHOLDER/$spin_frame}"
            # While f is open every row carries a label column on its left
            # (nav-jump.sh); the row itself is drawn as usual after it.
            NAV_JUMP_CELL=""
            [[ -z "$jump" ]] || _jump_cell "$i"
            if ((NAV_LAID_OUT)); then
                # Group view: the row is whole, indent and all.
                if [[ -n "${NAV_ROW_HEAD[$i]}" ]]; then
                    if ((${#body_lines[@]} > 0)); then
                        body_lines+=("")
                        body_idx+=(-2)
                        gaps=1
                    fi
                fi
                row="$display"
                if [[ $i -eq $selected_index ]]; then
                    _strip_ansi_into "$display"
                    row="${NAV_C_SELECTED}${NAV_STRIPPED}${NAV_C_NORMAL}"
                fi
            elif _row_is_project "${SESSION_IDS[$i]}"; then
                # A project row is the group header. Selected, it is shown
                # in reverse video with its own colours stripped (they would
                # reset the highlight part-way along the line).
                if [[ $i -eq $selected_index ]]; then
                    _strip_ansi_into "$display"
                    row="${NAV_C_SELECTED}${NAV_STRIPPED}${NAV_C_NORMAL}"
                else
                    row="$display"
                fi
            elif [[ $i -eq $selected_index ]]; then
                # Colours stripped, as on the other rows: a reset after the
                # icon ended the highlight before the title.
                _strip_ansi_into "$display"
                row="${NAV_C_SELECTED}  ${NAV_STRIPPED} ${NAV_C_NORMAL}"
            else
                row="  ${display}"
            fi
            if [[ -n "$jump" ]]; then
                _jump_fit "$row" "$jump_budget"
                row="$NAV_JUMP_FIT"
            fi
            ((i == selected_index)) && cur_line=${#body_lines[@]}
            body_lines+=("${NAV_JUMP_CELL}${row}")
            body_idx+=("$i")
        done

        local n
        if ((gaps && ${#body_lines[@]} > max_lines)); then
            # No room for the blank lines between groups.
            local -a all_lines=("${body_lines[@]}") all_idx=("${body_idx[@]}")
            local at_cur=$cur_line
            body_lines=()
            body_idx=()
            for ((n = 0; n < ${#all_lines[@]}; n++)); do
                ((all_idx[n] == -2)) && continue
                ((n == at_cur)) && cur_line=${#body_lines[@]}
                body_lines+=("${all_lines[$n]}")
                body_idx+=("${all_idx[$n]}")
            done
        fi

        local total=${#body_lines[@]}
        local shown=$total top=0 pin=-1
        if [[ $total -gt $max_lines ]]; then
            shown=$((max_lines - 1)) # keep one row for "+N above, +N below"
            [[ $shown -lt 1 ]] && shown=1
            # The heading a row is under: its group's, or its project's.
            local head=-1
            NAV_LINE_HEAD=()
            for ((n = 0; n < total; n++)); do
                i=${body_idx[$n]}
                if ((i == -1)); then
                    head=-1
                elif ((i >= 0)); then
                    if ((NAV_LAID_OUT)); then
                        [[ -n "${NAV_ROW_HEAD[$i]}" ]] && head=$n
                    elif _row_is_project "${SESSION_IDS[$i]}"; then
                        head=$n
                    fi
                fi
                NAV_LINE_HEAD[n]=$head
            done
            _scroll_window "$total" "$shown" "$cur_line"
            top=$NAV_SCROLL_TOP
            pin=$NAV_SCROLL_PIN
        fi
        for ((n = top; n < top + shown && n < total; n++)); do
            if ((n == top && pin >= 0)); then
                output+="${body_lines[$pin]}${eol}\n"
            else
                output+="${body_lines[$n]}${eol}\n"
            fi
        done
        if [[ $shown -lt $total ]]; then
            # Count hidden *sessions*, not hidden lines
            local hidden=0 above=0 more
            for ((n = 0; n < total; n++)); do
                if ((n >= top && n < top + shown && !(n == top && pin >= 0))) || ((n == pin)); then continue; fi
                i=${body_idx[$n]}
                ((i >= 0)) || continue
                # Headings and project rows are no sessions.
                nav_id_is_session "${SESSION_IDS[$i]}" || continue
                hidden=$((hidden + 1))
                if ((n <= top)); then above=$((above + 1)); fi
            done
            more="+$((hidden - above)) below"
            if ((hidden == 0)); then more=""; elif ((above == hidden)); then more="+$above above"; elif ((above > 0)); then more="+$above above, $more"; fi
            output+="${NAV_C_DIM}...${more:+ $more}${NAV_C_NORMAL}${eol}\n"
        fi
    fi

    # No trailing \n on the footer: if the frame fills the terminal exactly,
    # a final newline would still scroll the screen by one row on every
    # redraw. Keep the key list within 80 cells: a longer footer wraps and
    # the trailing binding is lost on an 80-wide capture.
    output+="${eol}\n"
    output+="${footer_line}${eol}"

    # Clear to end of screen. The ECMA-48 code itself rather than `tput ed`:
    # every terminal tmux emulates takes it, and tput was a fork per frame.
    local clear_eos=$'\033[J'

    # Single atomic write: hide cursor, move home, print, clear rest.
    # Cursor stays HIDDEN — the selection is the reverse-video row, so a
    # terminal cursor is never needed and, left visible, parks as a stray
    # block on the last line. The EXIT trap restores it; interactive
    # sub-flows (fzf, y/n) re-enable it themselves after their own clear.
    printf '\033[?25l\033[H%b%s' "$output" "$clear_eos"
    _NAV_FRAME_OUT="$output"
    _NAV_FRAME_GLYPH="$glyph"
    _NAV_FRAME_KEY="$frame_key"
}

# Show help screen
show_help() {
    clear
    echo -e "${NAV_C_HEADER}Navigator Help${NAV_C_NORMAL}"
    echo "  Navigation:"
    echo "    j / ↓      Move down;  k / ↑  up;  g / G  first / last session"
    echo "    / text     Search; n / N next / previous match (empty / clears)"
    echo "    f x y      Jump: type the two letters shown (x = block, y = row)"
    echo ""
    echo "  Actions:"
    echo "    Enter / i  Open the session (resumes a ○ dormant one first);"
    echo "               on a project row, type its first instruction (↵ starts)"
    echo "    r          Start ○/• dormant session(s), not a project's ✔ done ones"
    echo "    a          Add session (starts in the cursor's project and group)"
    echo "    c          Copy: new session that continues this conversation"
    echo "    D          Delete from Tower (transcript kept); a project, a group"
    echo "    Tab/S-Tab  Filter: All/Ask/Reply/Done"
    echo "    v          List by project or by group;  t  Tile (all at once)"
    echo "    : text     Run text as a Claude instruction in the background;"
    echo "               ↑/↓ history, result on the right   :q quit   ? this help"
    echo "    p / P      Move the session's profile / set the default for new ones"
    # Keep the help under 24 rows total: at 24 printed lines the final
    # newline scrolls the title off a default-size terminal.
    # Keep it within 80 columns: a wrapped line pushes the title off a 24-row
    # screen. Blank (no icon) is an idle session with nothing unread (#130).
    # The blank line before "Press any key" went to the second States line.
    echo "  States:  ${SPINNER_FRAMES[0]} working  • new output  ✚ not opened yet  ✔ done  ○ dormant"
    echo "           ◇ external  ✗/? gone  blank idle"
    echo "  Badges:  ✦N agents  ⚙N shells  ⚡N unmanaged claude in dir"
    echo "  Groups:  ⚑ conductor (↵ opens it)  [N notices] waiting to reach it"
    echo -e "${NAV_C_DIM}Press any key to continue...${NAV_C_NORMAL}"
    read -rsn1
}
