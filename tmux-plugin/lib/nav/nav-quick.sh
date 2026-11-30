#!/usr/bin/env bash
# shellcheck shell=bash
# nav-quick.sh - The `:` command line (value/006-nav-quick-command).
#
# As in vim, `:` opens a one-line prompt in place of the footer. What is
# typed is a built-in command only when the whole line is one's name — today
# just `q`, quit. Anything else is an instruction for Claude, run in the
# background by quick-exec.sh with the cursor row as its context; the prompt
# closes at once and the list takes keys again. Exact match, not prefix, so
# an instruction that happens to begin with "q" is never taken for quit.
#
# The person is not meant to watch runs. The list adds nothing while one
# runs or after one succeeds; a failure leaves one line in the footer until
# the next `:`. ↑/↓ at the prompt walk the past instructions (as vim's
# command history does), and while one is shown the right-hand pane shows
# that run's result — the view pane already shows "what is under the
# cursor", so the history needs no screen of its own.

# shellcheck source=../quick.sh
source "${BASH_SOURCE[0]%/*}/../quick.sh"

NAV_QUICK_PROMPT=0   # 1 while the `:` prompt is open
NAV_QUICK_INPUT=""   # text typed so far
NAV_QUICK_TAG=""     # "✓ 12:03" of the history entry shown, "" for none
NAV_QUICK_FOOTER=""  # prompt line, filled by _quick_footer
NAV_QUICK_NOTICE=""  # failure line shown in the footer, "" for none
NAV_QUICK_HIST=()    # run ids, newest first, read when the prompt opens
NAV_QUICK_POS=-1     # index into NAV_QUICK_HIST; -1 = the line being typed
NAV_QUICK_DRAFT=""   # the line being typed, kept while ↑ walks away from it

# Recompute the failure notice. Called on the refresh tick, not per frame:
# it reads a few small files per run.
_quick_refresh_notice() {
    NAV_QUICK_NOTICE=""
    quick_find_unseen_failure
    [[ -n "$QUICK_UNSEEN" ]] || return 0
    _quick_read "$QUICK_DIR/$QUICK_UNSEEN/prompt" || QUICK_LINE=""
    NAV_QUICK_NOTICE="✗ :$(truncate_display "$QUICK_LINE" 30) failed — : then ↑ to see why"
}

# The prompt line, into NAV_QUICK_FOOTER. Returns 1 when the prompt is
# closed. The input is cut from the left so the end being typed stays seen.
_quick_footer() {
    NAV_QUICK_FOOTER=""
    [[ $NAV_QUICK_PROMPT -eq 1 ]] || return 1
    local text="$NAV_QUICK_INPUT" tag=""
    [[ -n "$NAV_QUICK_TAG" ]] && tag="  $NAV_QUICK_TAG"
    _quick_tail "$text" 40
    text="$QUICK_TAIL"
    NAV_QUICK_FOOTER=":${text}▏${tag}  ↵:run ↑↓:history esc:cancel"
    return 0
}

# The last $2 cells of $1, into QUICK_TAIL; "…" + the last $2-1 cells when
# it is longer. Runs on every key while the prompt is open, so one pass over
# the bytes and no fork (cell widths as _utf8_walk counts them).
QUICK_TAIL=""
_quick_tail() {
    local LC_ALL=C
    local s="$1" max="$2" i=0 n lead nb cw total=0
    local -a starts=() widths=()
    n=${#s}
    while ((i < n)); do
        printf -v lead '%d' "'${s:$i:1}"
        ((lead < 0)) && lead=$((lead + 256))
        if ((lead < 0x80)); then
            nb=1 cw=1
        elif ((lead < 0xE0)); then
            nb=2 cw=1
        elif ((lead < 0xF0)); then
            nb=3 cw=2
        else
            nb=4 cw=2
        fi
        starts+=("$i")
        widths+=("$cw")
        total=$((total + cw))
        i=$((i + nb))
    done
    if ((total <= max)); then
        QUICK_TAIL="$s"
        return 0
    fi
    local k=0
    while ((total > max - 1)); do
        total=$((total - widths[k]))
        k=$((k + 1))
    done
    QUICK_TAIL="…${s:${starts[$k]}}"
}

# "✓ 12:03" for run $1, into NAV_QUICK_TAG.
_quick_tag() {
    local mark started
    quick_state "$1"
    case "$QUICK_STATE" in
        ok) mark="✓" ;;
        running) mark="⋯" ;;
        *) mark="✗" ;;
    esac
    _quick_read "$QUICK_DIR/$1/started" && started="$QUICK_LINE" || started=""
    if [[ "$started" =~ ^[0-9]+$ ]]; then
        _quick_strftime '%H:%M' "$started"
        # shellcheck disable=SC2153 # set by _quick_strftime (lib/quick.sh)
        NAV_QUICK_TAG="$mark $QUICK_TIME"
    else
        NAV_QUICK_TAG="$mark"
    fi
}

# Show history entry NAV_QUICK_POS: its instruction in the prompt, its
# result in the view pane. -1 brings back the line being typed and gives
# the view pane back to the cursor row.
_quick_show_pos() {
    if ((NAV_QUICK_POS < 0)); then
        NAV_QUICK_INPUT="$NAV_QUICK_DRAFT"
        NAV_QUICK_TAG=""
        quick_view_clear_mine
    else
        local id="${NAV_QUICK_HIST[$NAV_QUICK_POS]}"
        _quick_slurp "$QUICK_DIR/$id/prompt" || QUICK_TEXT=""
        NAV_QUICK_INPUT="$QUICK_TEXT"
        _quick_tag "$id"
        nav_owns_state && quick_view_set "$id"
    fi
    signal_view_update_async
}

# Cursor row as the run's context: id, what the row shows, its directory.
_quick_row_context() {
    local i="$1" id label dir
    id="${SESSION_IDS[$i]:-}"
    dir="${SESSION_DIRS[$i]:-}"
    _strip_ansi_into "${SESSION_DISPLAYS[$i]:-}"
    label="${NAV_STRIPPED//$SPIN_PLACEHOLDER/}"
    # Drop the indent and the state icon/badges ahead of the title.
    label="${label#"${label%%[![:space:]]*}"}"
    if _row_is_project "$id"; then
        dir=$(_row_project_dir "$id")
        label="${label%% ─*}"
    fi
    QUICK_ROW_ID="$id"
    QUICK_ROW_LABEL="$label"
    QUICK_ROW_DIR="$dir"
}

# The `:` prompt sub-loop. $1 = selected index. Leaves NAV_NEW_INDEX at the
# same row: nothing here moves the cursor.
quick_prompt() {
    local sel="$1" key="" rc=0 text
    NAV_QUICK_PROMPT=1
    NAV_QUICK_INPUT=""
    NAV_QUICK_DRAFT=""
    NAV_QUICK_TAG=""
    NAV_QUICK_POS=-1
    # Opening the prompt is noticing the failure: the history is right here.
    NAV_QUICK_NOTICE=""
    quick_mark_seen
    quick_list_runs
    NAV_QUICK_HIST=(${QUICK_IDS[@]+"${QUICK_IDS[@]}"})
    while true; do
        render_list "$sel"
        rc=0
        nav_read_key key "$TICK_INTERVAL" || rc=$?
        [[ $rc -eq 2 ]] && exit 0
        if [[ $rc -ne 0 ]]; then
            SPIN_TICK=$(((SPIN_TICK + 1) % 1000000))
            _flush_pending_view_signal
            # A run shown from the history may finish while it is shown.
            ((NAV_QUICK_POS >= 0)) && _quick_tag "${NAV_QUICK_HIST[$NAV_QUICK_POS]}"
            continue
        fi
        case "$key" in
            '') # Enter
                text="${NAV_QUICK_INPUT#"${NAV_QUICK_INPUT%%[![:space:]]*}"}"
                text="${text%"${text##*[![:space:]]}"}"
                _quick_close
                [[ -z "$text" ]] && break
                if [[ "$text" == q ]]; then
                    quit_navigator
                    break
                fi
                _quick_row_context "$sel"
                quick_start "$text" "$QUICK_ROW_ID" "$QUICK_ROW_LABEL" "$QUICK_ROW_DIR" >/dev/null ||
                    NAV_SEARCH_MSG="could not start the run"
                break
                ;;
            $'\x1b')
                nav_read_escape
                case "$NAV_ESC_SEQ" in
                    '')
                        _quick_close
                        break
                        ;;
                    '[A' | OA)
                        if ((NAV_QUICK_POS + 1 < ${#NAV_QUICK_HIST[@]})); then
                            ((NAV_QUICK_POS < 0)) && NAV_QUICK_DRAFT="$NAV_QUICK_INPUT"
                            NAV_QUICK_POS=$((NAV_QUICK_POS + 1))
                            _quick_show_pos
                        fi
                        ;;
                    '[B' | OB)
                        if ((NAV_QUICK_POS >= 0)); then
                            NAV_QUICK_POS=$((NAV_QUICK_POS - 1))
                            _quick_show_pos
                        fi
                        ;;
                esac
                ;;
            $'\x7f' | $'\b')
                if [[ -z "$NAV_QUICK_INPUT" ]]; then
                    _quick_close
                    break
                fi
                NAV_QUICK_INPUT="${NAV_QUICK_INPUT%?}"
                ;;
            $'\x15') # Ctrl-U
                NAV_QUICK_INPUT=""
                ;;
            [[:cntrl:]]) continue ;;
            *) NAV_QUICK_INPUT+="$key" ;;
        esac
    done
    NAV_NEW_INDEX="$sel"
}

# Close the prompt and give the view pane back to the cursor row.
_quick_close() {
    local had_view=0
    ((NAV_QUICK_POS >= 0)) && had_view=1
    NAV_QUICK_PROMPT=0
    NAV_QUICK_INPUT=""
    NAV_QUICK_TAG=""
    NAV_QUICK_POS=-1
    NAV_QUICK_HIST=()
    if ((had_view)); then
        quick_view_clear_mine
        signal_view_update_async
    fi
}
