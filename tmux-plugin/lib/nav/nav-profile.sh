#!/usr/bin/env bash
# shellcheck shell=bash
# nav-profile.sh - `p`/`P` profile picker and the row-level switch
# (value/012-provider-profiles).
#
# `p` on a session row picks the profile that session runs with, the same
# change as `tower profile switch` (a dormant session only records it; a live
# one keeps its conversation). `P` picks the whole-Tower default for new
# sessions. Both show a numbered picker on the footer line, as `/` and f do,
# and Esc cancels. Ctrl-P inside the first-instruction prompt (nav-newprompt.sh)
# cycles the profile of the session being started.

# Picker state.
NAV_PROFILE_PICK=""         # "" | move | default
NAV_PROFILE_PICK_ID=""       # the session row for "move"
NAV_PROFILE_PICK_NAMES=()    # candidate names, claude first
NAV_PROFILE_PICK_OK=()       # 1 when the candidate at that index is usable
NAV_PROFILE_PICK_MARK=""     # the name the * marks (session's, or the default)
NAV_PROFILE_PICK_CHOICE=""   # the chosen name, "" when cancelled
NAV_PROFILE_PICK_ERR=""      # PROFILE_ERR when the chosen one is unusable
NAV_PROFILE_FOOTER=""        # the footer line, filled by _profile_pick_footer

# The profile the first-instruction prompt will start with (nav-newprompt.sh).
NAV_NEWP_PROFILE=""

# The numbered picker line, into NAV_PROFILE_FOOTER. Returns 1 when the picker
# is closed. Up to nine candidates are numbered; a tenth and later are not
# reachable by digit (the user falls back to `tower profile switch`).
_profile_pick_footer() {
    local i n name mark=""
    NAV_PROFILE_FOOTER=""
    [[ -n "$NAV_PROFILE_PICK" ]] || return 1
    if [[ "$NAV_PROFILE_PICK" == default ]]; then
        NAV_PROFILE_FOOTER="New sessions use:"
    else
        NAV_PROFILE_FOOTER="Move this session to:"
    fi
    n=${#NAV_PROFILE_PICK_NAMES[@]}
    ((n > 9)) && n=9
    for ((i = 0; i < n; i++)); do
        name="${NAV_PROFILE_PICK_NAMES[$i]}"
        mark=""
        if [[ "${NAV_PROFILE_PICK_OK[$i]:-0}" != 1 ]]; then
            mark="✗"
        elif [[ "$name" == "$NAV_PROFILE_PICK_MARK" ]]; then
            mark="*"
        fi
        NAV_PROFILE_FOOTER+="  $((i + 1)) ${name}${mark}"
    done
    NAV_PROFILE_FOOTER+="  Esc:cancel"
    return 0
}

# Open the picker for $1 = "move" (session $2) or "default". Runs its own read
# loop like `/`; a digit picks, Esc cancels. The choice is left in
# NAV_PROFILE_PICK_CHOICE, with NAV_PROFILE_PICK_ERR set when the chosen
# definition is unusable. $3 = the index the list is drawn on.
profile_pick_open() {
    local kind="$1" id="${2:-}" index="${3:-0}" key="" rc=0 i name
    NAV_PROFILE_PICK_CHOICE=""
    NAV_PROFILE_PICK_ERR=""
    profile_names_set
    NAV_PROFILE_PICK_NAMES=("${PROFILE_NAMES[@]}")
    NAV_PROFILE_PICK_OK=()
    for ((i = 0; i < ${#NAV_PROFILE_PICK_NAMES[@]}; i++)); do
        name="${NAV_PROFILE_PICK_NAMES[$i]}"
        if profile_load "$name"; then NAV_PROFILE_PICK_OK[i]=1; else NAV_PROFILE_PICK_OK[i]=0; fi
    done
    NAV_PROFILE_PICK="$kind"
    NAV_PROFILE_PICK_ID="$id"
    if [[ "$kind" == default ]]; then
        profile_default_set
        NAV_PROFILE_PICK_MARK="$PROFILE_DEFAULT"
    else
        NAV_PROFILE_PICK_MARK="$PROFILE_CLAUDE"
        profile_of_set "$id" && NAV_PROFILE_PICK_MARK="$PROFILE_OF"
    fi
    while true; do
        render_list "$index"
        rc=0
        nav_read_key key "$TICK_INTERVAL" || rc=$?
        if [[ $rc -eq 2 ]]; then
            NAV_PROFILE_PICK=""
            exit 0
        fi
        if [[ $rc -ne 0 ]]; then
            SPIN_TICK=$(((SPIN_TICK + 1) % 1000000))
            _flush_pending_view_signal
            _quick_cmd_tick
            continue
        fi
        case "$key" in
            $'\x1b')
                # Esc cancels; drain an arrow's sequence so it does not leak.
                nav_read_escape
                break
                ;;
            [1-9])
                i=$((10#$key - 1))
                ((i < ${#NAV_PROFILE_PICK_NAMES[@]})) || continue
                name="${NAV_PROFILE_PICK_NAMES[$i]}"
                if [[ "${NAV_PROFILE_PICK_OK[$i]:-0}" == 1 ]]; then
                    NAV_PROFILE_PICK_CHOICE="$name"
                else
                    profile_load "$name" || true # fills PROFILE_ERR
                    NAV_PROFILE_PICK_ERR="$PROFILE_ERR"
                fi
                break
                ;;
        esac
    done
    NAV_PROFILE_PICK=""
    NAV_PROFILE_PICK_ID=""
    return 0
}

# Re-draw an existing row with the same icon and badges but a fresh label, so
# a dormant session's [name] mark changes the moment it is saved. Returns 1
# when the id is not present.
_mark_session_profile() {
    if ((NAV_LAID_OUT)); then
        _on_canon _mark_session_profile "$@"
        return
    fi
    local target="$1" i
    for ((i = 0; i < ${#SESSION_IDS[@]}; i++)); do
        if [[ "${SESSION_IDS[$i]}" == "$target" ]]; then
            _split_row_into "${SESSION_DISPLAYS[$i]}"
            SESSION_DISPLAYS[i]=$(_compose_row "$NAV_ROW_ICON" "$(_session_label "$target")" "$NAV_ROW_BADGES")
            return 0
        fi
    done
    return 1
}

# Why p cannot move a session in display state $1 (the same refusals as
# `tower profile switch`).
_profile_refuse_reason() {
    case "$1" in
        external) echo "Running outside Tower (◇) — switch it from its own terminal" ;;
        dead) echo "Its directory is gone (✗) — it cannot be started" ;;
        lost) echo "Its transcript is gone (?) — it cannot be started" ;;
        '') echo "Session not registered" ;;
    esac
}

# The `p` key. $1 = the row id, $2 = its index. Leaves the cursor in
# NAV_NEW_INDEX.
profile_pick_move() {
    local id="$1" index="$2" state name cur="" out rc=0
    NAV_NEW_INDEX="$index"
    if _row_is_project "$id" || _row_is_group "$id"; then
        _nav_hint "p moves a session; P sets the profile for new sessions"
        return 0
    fi
    state=$(get_display_state "$id")
    case "$state" in
        external | dead | lost | '')
            _nav_hint "$(_profile_refuse_reason "$state")"
            return 0
            ;;
    esac
    profile_of_set "$id" && cur="$PROFILE_OF"
    [[ -n "$cur" ]] || cur="$PROFILE_CLAUDE"
    profile_names_set
    # A session whose definition was removed can still move back to claude.
    if ((${#PROFILE_NAMES[@]} < 2)) && [[ "$cur" == "$PROFILE_CLAUDE" ]]; then
        _nav_hint 'No other profile — see "tower profile list" to add one'
        return 0
    fi
    profile_pick_open move "$id" "$index"
    if [[ -n "$NAV_PROFILE_PICK_ERR" ]]; then
        _nav_hint "✗ $NAV_PROFILE_PICK_ERR"
        return 0
    fi
    name="$NAV_PROFILE_PICK_CHOICE"
    [[ -n "$name" ]] || return 0
    if [[ "$name" == "$cur" ]]; then
        return 0
    fi
    # The same switch as `tower profile switch`, dormant rows too: it reads the
    # state again, which may have changed while the picker was open. It holds
    # the key loop for a few seconds, so say so, and drop the keys typed
    # meanwhile rather than replay them onto the list.
    printf '\n  %sMoving to %s…%s\n' "$NAV_C_DIM" "$name" "$NAV_C_NORMAL"
    out=$(TOWER_QUIET_ERRORS=1 "$SCRIPT_DIR/profile.sh" switch "$name" --session "$id" 2>&1) || rc=$?
    _drop_typed_ahead
    if ((rc == 0)); then
        if [[ "$out" == "Will start with "* ]]; then
            _mark_session_profile "$id" || true
        else
            _mark_session_starting "$id" || true
        fi
        _settle_after_change "$index" >/dev/null
        _nav_hint "$out"
    else
        local reason
        reason=$(_strip_ansi_str "$out")
        _nav_hint "✗ ${reason#Error: }"
    fi
    return 0
}

# The `P` key: pick the whole-Tower default for new sessions. $1 = the index.
profile_pick_default() {
    local index="$1" name
    NAV_NEW_INDEX="$index"
    profile_names_set
    if ((${#PROFILE_NAMES[@]} < 2)); then
        _nav_hint 'No other profile — see "tower profile list" to add one'
        return 0
    fi
    profile_pick_open default "" "$index"
    if [[ -n "$NAV_PROFILE_PICK_ERR" ]]; then
        _nav_hint "✗ $NAV_PROFILE_PICK_ERR"
        return 0
    fi
    name="$NAV_PROFILE_PICK_CHOICE"
    [[ -n "$name" ]] || return 0
    profile_default_set
    [[ "$name" == "$PROFILE_DEFAULT" ]] && return 0
    if ! profile_default_write "$name"; then
        _nav_hint "✗ $PROFILE_ERR"
        return 0
    fi
    _nav_hint "New sessions use $name"
    return 0
}

# Cycle the first-instruction prompt's profile to the next candidate, into
# NAV_NEWP_PROFILE. claude wraps around to the first .env name.
_profile_cycle_new() {
    local cur="${NAV_NEWP_PROFILE:-$PROFILE_CLAUDE}" i n
    profile_names_set
    n=${#PROFILE_NAMES[@]}
    ((n < 2)) && { NAV_NEWP_PROFILE="$PROFILE_CLAUDE"; return 0; }
    for ((i = 0; i < n; i++)); do
        if [[ "${PROFILE_NAMES[$i]}" == "$cur" ]]; then
            NAV_NEWP_PROFILE="${PROFILE_NAMES[$(((i + 1) % n))]}"
            return 0
        fi
    done
    # The current name left the list (its definition was removed): start again.
    NAV_NEWP_PROFILE="$PROFILE_CLAUDE"
}
