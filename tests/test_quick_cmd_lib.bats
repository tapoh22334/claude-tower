#!/usr/bin/env bats
# lib/quick-cmd.sh and the `:` view pieces, below the acceptance level
# (tests/test_acceptance_006.bats). Each test pins a defect the pre-PR
# review of #137 found: a footer that stalled on long input, two runs in one
# second sharing a record, a second Navigator clearing the first one's view,
# a result card that scrolled its heading away, and a view pane left
# detached after the history closed.

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
VIEW="$PROJECT_ROOT/tmux-plugin/scripts/navigator-view.sh"

setup() {
    source_common
    setup_test_env
    export LC_ALL=C.UTF-8
    export QUICK_CMD_EXEC="$CLAUDE_TOWER_TEST_ROOT/noop-exec"
    printf '#!/usr/bin/env bash\nexit 0\n' >"$QUICK_CMD_EXEC"
    chmod +x "$QUICK_CMD_EXEC"
}

teardown() {
    teardown_test_env
}

@test "quick footer: a 300-character instruction is cut to 40 cells without stalling the key" {
    # Timed in a plain bash: bats' DEBUG trap makes every command slow.
    run bash -c '
        exec 2>/dev/null
        source "'"$NAV"'"
        NAV_QUICK_CMD_PROMPT=1
        NAV_QUICK_CMD_INPUT="$(printf "x%.0s" $(seq 1 300))END"
        t0=$(date +%s%N)
        _quick_cmd_footer
        t1=$(date +%s%N)
        echo "ms=$(((t1 - t0) / 1000000))"
        printf "%s\n" "$NAV_QUICK_CMD_FOOTER"
    '
    [ "$status" -eq 0 ]
    # It runs once per key; the review measured 6 s before the fix.
    # stderr is in $output too (a setlocale warning on some hosts).
    local ms
    ms=$(printf '%s\n' "$output" | sed -n 's/^ms=//p')
    ((ms < 300))
    NAV_QUICK_CMD_FOOTER=$(printf '%s\n' "$output" | grep '^:')
    [[ "$NAV_QUICK_CMD_FOOTER" == ":…"*"END▏"* ]]
    local shown="${NAV_QUICK_CMD_FOOTER%%▏*}"
    shown="${shown#:}"
    [ "$(printf '%s' "$shown" | wc -m)" -eq 40 ]
}

@test "quick footer: wide characters are kept whole and counted as two cells" {
    source "$NAV" 2>/dev/null || true
    _quick_cmd_tail "すべてのセッションの名前を最新の内容にしてくださいお願いします" 20
    [[ "$QUICK_CMD_TAIL" == "…"* ]]
    # "…" plus 9 two-cell characters = 19 cells, nothing split mid-character.
    [ "$(printf '%s' "$QUICK_CMD_TAIL" | wc -m)" -eq 10 ]
    [[ "$QUICK_CMD_TAIL" == *"お願いします" ]]
    _quick_cmd_tail "short" 20
    [ "$QUICK_CMD_TAIL" = short ]
}

@test "quick_cmd_start: two runs sent in the same second get two records" {
    source "$PROJECT_ROOT/tmux-plugin/lib/quick-cmd.sh"
    local a b
    a=$(quick_cmd_start first "" "" "")
    b=$(quick_cmd_start second "" "" "")
    [ "$a" != "$b" ]
    [ "$(cat "$CLAUDE_TOWER_QUICK_CMD_DIR/$a/prompt")" = first ]
    [ "$(cat "$CLAUDE_TOWER_QUICK_CMD_DIR/$b/prompt")" = second ]
    # Newest first, and the second one is the newest.
    quick_cmd_list_runs
    [ "${QUICK_CMD_IDS[0]}" = "$b" ]
}

@test "quick view: closing the prompt in another Navigator leaves this one's run shown" {
    source "$PROJECT_ROOT/tmux-plugin/lib/quick-cmd.sh"
    mkdir -p "${QUICK_CMD_VIEW_FILE%/*}"
    sleep 30 &
    local other=$!
    printf '%s run-x\n' "$other" >"$QUICK_CMD_VIEW_FILE"
    quick_cmd_view_clear_mine
    [ -f "$QUICK_CMD_VIEW_FILE" ]
    quick_cmd_view_set run-y
    quick_cmd_view_clear_mine
    [ ! -f "$QUICK_CMD_VIEW_FILE" ]
    kill "$other"
}

@test "quick view: no runs yet does not trip set -u (empty array expansion)" {
    run bash -c '
        set -u
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/quick-cmd.sh"
        quick_cmd_list_runs
        quick_cmd_mark_seen
        echo "runs=[${#QUICK_CMD_IDS[@]}]"
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *"runs=[0]"* ]]
}

@test "result card: a long result is cut to the pane, keeps its heading, ends without a newline" {
    local id=20261130-100000-1
    local d="$CLAUDE_TOWER_QUICK_CMD_DIR/$id"
    mkdir -p "$d"
    printf 'rename them \\c all\n' >"$d/prompt"
    printf 'tower_a\talpha\t/tmp\n' >"$d/row"
    echo 1767225600 >"$d/started"
    echo failed >"$d/status"
    seq -f 'line %g' 1 30 >"$d/output"
    run bash -c '
        exec 2>/dev/null
        source "'"$VIEW"'"
        _term_lines() { echo 10; }
        _term_cols() { echo 60; }
        show_quick_cmd_card '"$id"'
        printf SENTINEL
    '
    [ "$status" -eq 0 ]
    local text
    text=$(printf '%s' "$output" | grep -v 'setlocale' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g')
    [ "$(printf '%s\n' "$text" | wc -l)" -le 10 ]
    [[ "$text" == *':rename them \c all'* ]]
    [[ "$text" == *"State : ✗ failed"* ]]
    [[ "$text" == *"more lines in"* ]]
    [[ "$text" != *"line 30"* ]]
    # The sentinel sits on the last line: no newline after the card.
    [[ "$(printf '%s\n' "$text" | tail -n 1)" == *SENTINEL ]]
}

@test "view pane: returning from an attach forgets it, so a still-selected session is attached again" {
    # The `:` history detaches the view client; if the history closes before
    # the view loop drew its card, last_attached must not still name the
    # session or the pane stays detached until the cursor moves.
    run sed -n '/Returned from session attachment/,/fi/p' "$VIEW"
    [ "$status" -eq 0 ]
    [[ "$output" == *'last_attached=""'* ]]
    [[ "$output" != *'last_attached="$selected"'* ]]
}

# #147 moved the record from ~/.claude-tower/quick to quick-cmd; the history
# must come along, once, and only for the default place.
@test "quick-cmd.sh: moves the old ~/.claude-tower/quick record to quick-cmd once" {
    local home="$CLAUDE_TOWER_TEST_ROOT/home"
    mkdir -p "$home/.claude-tower/quick/20260101-000000-1"
    run env -u CLAUDE_TOWER_QUICK_CMD_DIR HOME="$home" bash -c "source '$PROJECT_ROOT/tmux-plugin/lib/quick-cmd.sh'; echo \"\$QUICK_CMD_DIR\""
    [ "$status" -eq 0 ]
    [ -d "$home/.claude-tower/quick-cmd/20260101-000000-1" ]
    [ ! -e "$home/.claude-tower/quick" ]
    # A directory named by the environment is left alone.
    mkdir -p "$home/.claude-tower/quick/x"
    run env CLAUDE_TOWER_QUICK_CMD_DIR="$home/other" HOME="$home" bash -c "source '$PROJECT_ROOT/tmux-plugin/lib/quick-cmd.sh'"
    [ -d "$home/.claude-tower/quick/x" ]
}

# A pid the worker left behind can be reused by any later process; only a
# quick-cmd worker counts as the run still going (#147 review).
@test "quick_cmd_state: a reused pid that is not a worker does not keep a run running" {
    local d="$CLAUDE_TOWER_QUICK_CMD_DIR/20260101-000000-9"
    mkdir -p "$d"
    echo "$$" >"$d/pid"
    echo 1767225600 >"$d/started"
    source "$PROJECT_ROOT/tmux-plugin/lib/quick-cmd.sh"
    quick_cmd_state 20260101-000000-9
    [ "$QUICK_CMD_STATE" = failed ]
}

# An old Navigator still running after the upgrade starts its run through
# the quick-exec.sh shim, in the old directory. The worker sources the new
# library before it writes its pid; the migration must not move that run
# out from under it (#147 review).
@test "quick-exec.sh shim: a run started in the old directory finishes there" {
    local home="$CLAUDE_TOWER_TEST_ROOT/home" r
    r="$home/.claude-tower/quick/20261201-000000-1"
    mkdir -p "$r"
    printf 'hello\n' >"$r/prompt"
    printf 'tower_a\talpha\t/tmp\n' >"$r/row"
    date +%s >"$r/started"
    cat >"$CLAUDE_TOWER_TEST_ROOT/fake-ok" <<'FAKE'
#!/usr/bin/env bash
cat >/dev/null
echo '{"is_error":false,"result":"{}","structured_output":{"done":true,"report":"ok"},"permission_denials":[]}'
FAKE
    chmod +x "$CLAUDE_TOWER_TEST_ROOT/fake-ok"
    run env -u CLAUDE_TOWER_QUICK_CMD_DIR HOME="$home" CLAUDE_TOWER_QUICK_CMD_CLAUDE="$CLAUDE_TOWER_TEST_ROOT/fake-ok" \
        bash "$PROJECT_ROOT/tmux-plugin/scripts/quick-exec.sh" "$r"
    [ "$status" -eq 0 ]
    [ "$(cat "$r/status")" = ok ]
}
