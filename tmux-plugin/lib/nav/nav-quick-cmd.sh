#!/usr/bin/env bash
# shellcheck shell=bash
# nav-quick-cmd.sh - The `:` command line (value/006-nav-quick-command).
#
# As in vim, `:` opens a one-line prompt in place of the footer. What is
# typed is a built-in command only when the whole line is one's name — today
# just `q`, quit. Anything else is an instruction for Claude, run in the
# background by quick-cmd-exec.sh with the cursor row as its context; the prompt
# closes at once and the list takes keys again. Exact match, not prefix, so
# an instruction that happens to begin with "q" is never taken for quit.
#
# The person is not meant to watch runs. The only sign of one is a mark at
# the right end of the list header (#147): `:` and a spinner while it runs,
# `:✓` for a few seconds after it succeeds, `:✗` until the next `:` after
# it fails. ↑/↓ at the prompt walk the past instructions (as vim's
# command history does), and while one is shown the right-hand pane shows
# that run's result — the view pane already shows "what is under the
# cursor", so the history needs no screen of its own.

# shellcheck source=../quick-cmd.sh
source "${BASH_SOURCE[0]%/*}/../quick-cmd.sh"

NAV_QUICK_CMD_PROMPT=0   # 1 while the `:` prompt is open
NAV_QUICK_CMD_INPUT=""   # text typed so far
NAV_QUICK_CMD_TAG=""     # "✓ 12:03" of the history entry shown, "" for none
NAV_QUICK_CMD_FOOTER=""  # prompt line, filled by _quick_cmd_footer
NAV_QUICK_CMD_HIST=()    # run ids, newest first, read when the prompt opens
NAV_QUICK_CMD_POS=-1     # index into NAV_QUICK_CMD_HIST; -1 = the line being typed
NAV_QUICK_CMD_DRAFT=""   # the line being typed, kept while ↑ walks away from it

# What the header's status mark shows (#147): "" (nothing), running,
# failed or ok. Enter on `:` changed nothing on screen before, so a person
# could not tell a sent instruction from a lost one.
#   running  any run still going; NAV_QUICK_CMD_RUNNING counts them
#   failed   a failed run nobody has noticed (opening `:` notices it)
#   ok       the run that finished last succeeded, less than
#            QUICK_CMD_OK_SHOWN seconds ago (by finish time, not start:
#            a long run that ends after a short one is the news)
# running wins over failed, failed over ok. Recomputed on the refresh tick
# and right after a run starts or the prompt opens, not per frame: it reads
# a few small files per run.
NAV_QUICK_CMD_STATUS=""
NAV_QUICK_CMD_RUNNING=0
QUICK_CMD_OK_SHOWN="${CLAUDE_TOWER_QUICK_CMD_OK_SHOWN:-5}"
_quick_cmd_refresh_status() {
    local id n=0 unseen="" last_fin=-1 last_ok=0
    NAV_QUICK_CMD_STATUS=""
    NAV_QUICK_CMD_RUNNING=0
    quick_cmd_list_runs
    _quick_cmd_now
    # ${a[@]+...}: an empty array is "unbound" under set -u before bash 4.4.
    for id in ${QUICK_CMD_IDS[@]+"${QUICK_CMD_IDS[@]}"}; do
        ((n++ >= 20)) && break
        quick_cmd_state "$id"
        if [[ "$QUICK_CMD_STATE" == running ]]; then
            NAV_QUICK_CMD_RUNNING=$((NAV_QUICK_CMD_RUNNING + 1))
            continue
        fi
        if [[ "$QUICK_CMD_STATE" == failed && -z "$unseen" && ! -f "$QUICK_CMD_DIR/$id/seen" ]]; then
            unseen="$id"
        fi
        if _quick_cmd_read "$QUICK_CMD_DIR/$id/finished" && [[ "$QUICK_CMD_LINE" =~ ^[0-9]+$ ]] &&
            ((QUICK_CMD_LINE > last_fin)); then
            last_fin=$QUICK_CMD_LINE
            last_ok=0
            [[ "$QUICK_CMD_STATE" == ok ]] && last_ok=1
        fi
    done
    if ((NAV_QUICK_CMD_RUNNING > 0)); then
        NAV_QUICK_CMD_STATUS=running
    elif [[ -n "$unseen" ]]; then
        NAV_QUICK_CMD_STATUS=failed
    elif ((last_ok && QUICK_CMD_NOW - last_fin < QUICK_CMD_OK_SHOWN)); then
        NAV_QUICK_CMD_STATUS=ok
    fi
    return 0
}

# Recompute the status on a sub-loop's refresh tick: `/`, `f` and the `:`
# prompt draw the header too, and a run ending while one is open would
# otherwise keep spinning until it closes.
_quick_cmd_tick() {
    ((SPIN_TICK % TICKS_PER_REFRESH == 0)) && _quick_cmd_refresh_status
    return 0
}

# The header's status mark into NAV_QUICK_CMD_MARK (coloured) and its width
# in cells into NAV_QUICK_CMD_MARK_W; both empty/0 when there is nothing to
# show. $1 = the spinner frame of this render. Only ":" and a symbol: the
# `:` ties it to the key that started the run, and no name is needed (#147).
NAV_QUICK_CMD_MARK=""
NAV_QUICK_CMD_MARK_W=0
_quick_cmd_mark() {
    local spin="$1" count=""
    NAV_QUICK_CMD_MARK=""
    NAV_QUICK_CMD_MARK_W=0
    case "$NAV_QUICK_CMD_STATUS" in
        running)
            ((NAV_QUICK_CMD_RUNNING > 1)) && count="$NAV_QUICK_CMD_RUNNING"
            NAV_QUICK_CMD_MARK="${NAV_C_ACCENT}:${spin}${count}${NAV_C_NORMAL}"
            NAV_QUICK_CMD_MARK_W=$((2 + ${#count}))
            ;;
        failed)
            NAV_QUICK_CMD_MARK="${NAV_C_ERROR}:✗${NAV_C_NORMAL}"
            NAV_QUICK_CMD_MARK_W=2
            ;;
        ok)
            NAV_QUICK_CMD_MARK="${NAV_C_ACCENT}:✓${NAV_C_NORMAL}"
            NAV_QUICK_CMD_MARK_W=2
            ;;
        *) return 1 ;;
    esac
    return 0
}

# The prompt line, into NAV_QUICK_CMD_FOOTER. Returns 1 when the prompt is
# closed. The input is cut from the left so the end being typed stays seen.
_quick_cmd_footer() {
    NAV_QUICK_CMD_FOOTER=""
    [[ $NAV_QUICK_CMD_PROMPT -eq 1 ]] || return 1
    local text="$NAV_QUICK_CMD_INPUT" tag=""
    [[ -n "$NAV_QUICK_CMD_TAG" ]] && tag="  $NAV_QUICK_CMD_TAG"
    _quick_cmd_tail "$text" 40
    text="$QUICK_CMD_TAIL"
    NAV_QUICK_CMD_FOOTER=":${text}▏${tag}  ↵:run ↑↓:history esc:cancel"
    return 0
}

# The last $2 cells of $1, into QUICK_CMD_TAIL; "…" + the last $2-1 cells when
# it is longer. Runs on every key while the prompt is open, so one pass over
# the bytes and no fork (cell widths as _utf8_walk counts them).
QUICK_CMD_TAIL=""
_quick_cmd_tail() {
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
        QUICK_CMD_TAIL="$s"
        return 0
    fi
    local k=0
    while ((total > max - 1)); do
        total=$((total - widths[k]))
        k=$((k + 1))
    done
    QUICK_CMD_TAIL="…${s:${starts[$k]}}"
}

# "✓ 12:03" for run $1, into NAV_QUICK_CMD_TAG.
_quick_cmd_tag() {
    local mark started
    quick_cmd_state "$1"
    case "$QUICK_CMD_STATE" in
        ok) mark="✓" ;;
        running) mark="⋯" ;;
        *) mark="✗" ;;
    esac
    _quick_cmd_read "$QUICK_CMD_DIR/$1/started" && started="$QUICK_CMD_LINE" || started=""
    if [[ "$started" =~ ^[0-9]+$ ]]; then
        _quick_cmd_strftime '%H:%M' "$started"
        # shellcheck disable=SC2153 # set by _quick_cmd_strftime (lib/quick-cmd.sh)
        NAV_QUICK_CMD_TAG="$mark $QUICK_CMD_TIME"
    else
        NAV_QUICK_CMD_TAG="$mark"
    fi
}

# Show history entry NAV_QUICK_CMD_POS: its instruction in the prompt, its
# result in the view pane. -1 brings back the line being typed and gives
# the view pane back to the cursor row.
_quick_cmd_show_pos() {
    if ((NAV_QUICK_CMD_POS < 0)); then
        NAV_QUICK_CMD_INPUT="$NAV_QUICK_CMD_DRAFT"
        NAV_QUICK_CMD_TAG=""
        quick_cmd_view_clear_mine
    else
        local id="${NAV_QUICK_CMD_HIST[$NAV_QUICK_CMD_POS]}"
        _quick_cmd_slurp "$QUICK_CMD_DIR/$id/prompt" || QUICK_CMD_TEXT=""
        NAV_QUICK_CMD_INPUT="$QUICK_CMD_TEXT"
        _quick_cmd_tag "$id"
        nav_owns_state && quick_cmd_view_set "$id"
    fi
    signal_view_update_async
}

# Cursor row as the run's context: id, what the row shows, its directory.
_quick_cmd_row_context() {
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
    elif _row_is_group "$id"; then
        dir=""
    fi
    QUICK_CMD_ROW_ID="$id"
    QUICK_CMD_ROW_LABEL="$label"
    QUICK_CMD_ROW_DIR="$dir"
}

# The `:` prompt sub-loop. $1 = selected index. Leaves NAV_NEW_INDEX at the
# same row: nothing here moves the cursor.
quick_cmd_prompt() {
    local sel="$1" key="" rc=0 text
    NAV_QUICK_CMD_PROMPT=1
    NAV_QUICK_CMD_INPUT=""
    NAV_QUICK_CMD_DRAFT=""
    NAV_QUICK_CMD_TAG=""
    NAV_QUICK_CMD_POS=-1
    # Opening the prompt is noticing the failure: the history is right here.
    quick_cmd_mark_seen
    _quick_cmd_refresh_status
    quick_cmd_list_runs
    NAV_QUICK_CMD_HIST=(${QUICK_CMD_IDS[@]+"${QUICK_CMD_IDS[@]}"})
    while true; do
        render_list "$sel"
        rc=0
        nav_read_key key "$TICK_INTERVAL" || rc=$?
        [[ $rc -eq 2 ]] && exit 0
        if [[ $rc -ne 0 ]]; then
            SPIN_TICK=$(((SPIN_TICK + 1) % 1000000))
            _flush_pending_view_signal
            _quick_cmd_tick
            # A run shown from the history may finish while it is shown.
            ((NAV_QUICK_CMD_POS >= 0)) && _quick_cmd_tag "${NAV_QUICK_CMD_HIST[$NAV_QUICK_CMD_POS]}"
            continue
        fi
        case "$key" in
            '') # Enter
                text="${NAV_QUICK_CMD_INPUT#"${NAV_QUICK_CMD_INPUT%%[![:space:]]*}"}"
                text="${text%"${text##*[![:space:]]}"}"
                _quick_cmd_close
                [[ -z "$text" ]] && break
                if [[ "$text" == q ]]; then
                    quit_navigator
                    break
                fi
                _quick_cmd_row_context "$sel"
                quick_cmd_start "$text" "$QUICK_CMD_ROW_ID" "$QUICK_CMD_ROW_LABEL" "$QUICK_CMD_ROW_DIR" >/dev/null ||
                    NAV_SEARCH_MSG="could not start the run"
                # Show the spinner at once, not at the next refresh tick.
                _quick_cmd_refresh_status
                break
                ;;
            $'\x1b')
                nav_read_escape
                case "$NAV_ESC_SEQ" in
                    '')
                        _quick_cmd_close
                        break
                        ;;
                    '[A' | OA)
                        if ((NAV_QUICK_CMD_POS + 1 < ${#NAV_QUICK_CMD_HIST[@]})); then
                            ((NAV_QUICK_CMD_POS < 0)) && NAV_QUICK_CMD_DRAFT="$NAV_QUICK_CMD_INPUT"
                            NAV_QUICK_CMD_POS=$((NAV_QUICK_CMD_POS + 1))
                            _quick_cmd_show_pos
                        fi
                        ;;
                    '[B' | OB)
                        if ((NAV_QUICK_CMD_POS >= 0)); then
                            NAV_QUICK_CMD_POS=$((NAV_QUICK_CMD_POS - 1))
                            _quick_cmd_show_pos
                        fi
                        ;;
                esac
                ;;
            $'\x7f' | $'\b')
                if [[ -z "$NAV_QUICK_CMD_INPUT" ]]; then
                    _quick_cmd_close
                    break
                fi
                NAV_QUICK_CMD_INPUT="${NAV_QUICK_CMD_INPUT%?}"
                ;;
            $'\x15') # Ctrl-U
                NAV_QUICK_CMD_INPUT=""
                ;;
            [[:cntrl:]]) continue ;;
            *) NAV_QUICK_CMD_INPUT+="$key" ;;
        esac
    done
    NAV_NEW_INDEX="$sel"
}

# Close the prompt and give the view pane back to the cursor row.
_quick_cmd_close() {
    local had_view=0
    ((NAV_QUICK_CMD_POS >= 0)) && had_view=1
    NAV_QUICK_CMD_PROMPT=0
    NAV_QUICK_CMD_INPUT=""
    NAV_QUICK_CMD_TAG=""
    NAV_QUICK_CMD_POS=-1
    NAV_QUICK_CMD_HIST=()
    if ((had_view)); then
        quick_cmd_view_clear_mine
        signal_view_update_async
    fi
}
