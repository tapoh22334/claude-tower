#!/usr/bin/env bats
# Acceptance for 006-nav-quick-command: `:` runs an instruction as a
# background Claude, keeps a record of it, shows only failures, walks the
# history with ↑/↓, and `:q` is the only way to quit.
# Test names equal the scenario names in
# value/006-nav-quick-command/acceptance/006-nav-quick-command.feature.
#
# The real claude is never called: CLAUDE_TOWER_QUICK_CMD_CLAUDE points at a fake
# that records its working directory, arguments, stdin and session id, and
# answers as FAKE_MODE says (ok | fail | deny).

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

setup() {
    source_common
    setup_test_env
    export LC_ALL=C.UTF-8
    export CLAUDE_TOWER_QUICK_CMD_DIR="$CLAUDE_TOWER_TEST_ROOT/quick"
    FAKE_LOG="$CLAUDE_TOWER_TEST_ROOT/fake"
    mkdir -p "$FAKE_LOG"
    export FAKE_LOG
    export FAKE_MODE=ok
    PROJ="$CLAUDE_TOWER_TEST_ROOT/proj"
    ALPHA="$CLAUDE_TOWER_TEST_ROOT/alpha"
    mkdir -p "$PROJ" "$ALPHA"
    export CLAUDE_TOWER_QUICK_CMD_CLAUDE="$CLAUDE_TOWER_TEST_ROOT/fake-claude"
    cat >"$CLAUDE_TOWER_QUICK_CMD_CLAUDE" <<'EOF'
#!/usr/bin/env bash
pwd >"$FAKE_LOG/cwd"
printf '%s\n' "$@" >"$FAKE_LOG/args"
cat >"$FAKE_LOG/stdin"
ps -o sid= -p $$ | tr -d ' ' >"$FAKE_LOG/sid"
case "$FAKE_MODE" in
    ok) echo '{"is_error":false,"result":"{}","structured_output":{"done":true,"report":"renamed 3 sessions"},"permission_denials":[]}' ;;
    fail) echo '{"is_error":true,"result":"boom"}'; exit 1 ;;
    notdone) echo '{"is_error":false,"result":"{}","structured_output":{"done":false,"report":"I did not try: writes are denied"},"permission_denials":[]}' ;;
    slow) while [[ ! -f "$FAKE_LOG/go" ]]; do sleep 0.1; done; echo '{"is_error":false,"result":"{}","structured_output":{"done":true,"report":"took a while"},"permission_denials":[]}' ;;
    nodone) echo '{"is_error":false,"result":"done, I think","permission_denials":[]}' ;;
    deny) echo '{"is_error":false,"result":"{}","structured_output":{"done":true,"report":"renamed it; reading the transcript was denied"},"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"touch x"}}]}' ;;
esac
EOF
    chmod +x "$CLAUDE_TOWER_QUICK_CMD_CLAUDE"
}

teardown() {
    teardown_test_env
}

# The header line of the last `run render_list`. Not ${lines[0]}: this
# host's bash prints setlocale warnings into $output first.
_hdr() { printf '%s\n' "${lines[@]}" | grep -m1 "Sessions"; }

# $1 contains ":" + a spinner frame + $2. Spelled out frame by frame: a
# bracket of multibyte characters matches single bytes in the C locale.
_has_spin() {
    local f
    for f in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧; do
        [[ "$1" == *":$f$2"* ]] && return 0
    done
    return 1
}

# The list as the prompt sees it: a project row and one session row under it.
_fixture() {
    VIEW_LOG="$CLAUDE_TOWER_TEST_ROOT/view-signals"
    : >"$VIEW_LOG"
    # Each redirect records which run the view pane would show then.
    signal_view_update_async() {
        if quick_cmd_view_run; then echo "run:$QUICK_CMD_VIEW_RUN" >>"$VIEW_LOG"; else echo "row" >>"$VIEW_LOG"; fi
    }
    _flush_pending_view_signal() { :; }
    quit_navigator() { echo QUIT >"$FAKE_LOG/quit"; }
    TOWER_TERM_LINES=24
    TOWER_TERM_COLS=80
    tput() { return 1; }
    SESSION_IDS=("dir:$ALPHA" "tower_a")
    SESSION_DIRS=("$ALPHA" "$PROJ")
    SESSION_DISPLAYS=($'\033[1;36malpha\033[0m ─────' "  ○ fix the login bug")
    SESSION_HEADERS=()
    BROKEN_START=-1
    NAV_SEARCH_QUERY=""
    NAV_SEARCH_MSG=""
    set_nav_selected "tower_a"
}

# Wait (up to 5 s) for the newest run to be over; echo its directory.
_wait_run() {
    local d i
    for ((i = 0; i < 50; i++)); do
        quick_cmd_list_runs
        if ((${#QUICK_CMD_IDS[@]} > 0)); then
            d="$CLAUDE_TOWER_QUICK_CMD_DIR/${QUICK_CMD_IDS[0]}"
            [[ -f "$d/status" ]] && { echo "$d"; return 0; }
        fi
        sleep 0.1
    done
    echo "$d"
    return 1
}

# A finished run written directly, for the history scenarios. $1 id,
# $2 prompt, $3 status, $4 started epoch.
_seed_run() {
    local d="$CLAUDE_TOWER_QUICK_CMD_DIR/$1"
    mkdir -p "$d"
    printf '%s\n' "$2" >"$d/prompt"
    printf 'tower_a\tfix the login bug\t%s\n' "$PROJ" >"$d/row"
    printf '%s\n' "$4" >"$d/started"
    printf '%s\n' "$4" >"$d/finished"
    printf 'the reply to %s\n' "$2" >"$d/output"
    printf '%s\n' "$3" >"$d/status"
}

@test "指示を書いて Enter を押すと、入力欄が閉じて実行が始まり、一覧には何も加わらない" {
    source "$NAV" 2>/dev/null || true
    _fixture
    # While the prompt is open the footer is the prompt line.
    NAV_QUICK_CMD_PROMPT=1
    NAV_QUICK_CMD_INPUT="rename all"
    run render_list 1
    [[ "$output" == *":rename all▏"* ]]
    NAV_QUICK_CMD_PROMPT=0
    NAV_QUICK_CMD_INPUT=""

    quick_cmd_prompt 1 >/dev/null < <(printf 'rename all\n')
    [ "$NAV_QUICK_CMD_PROMPT" -eq 0 ]
    [ "$NAV_NEW_INDEX" -eq 1 ]
    run _wait_run
    [ "$status" -eq 0 ]
    [ -f "$FAKE_LOG/args" ]
    [ "$(cat "$output/status")" = ok ]
    # Success shows :✓ on the header for a few seconds, then nothing; the
    # footer stays the key list throughout.
    _quick_cmd_refresh_status
    [ "$NAV_QUICK_CMD_STATUS" = ok ]
    run render_list 1
    [[ "$(_hdr)" == *":✓"* ]]
    [[ "$output" == *"j/k:nav"* ]]
    [[ "$output" != *"✗"* ]]
    QUICK_CMD_OK_SHOWN=0
    _quick_cmd_refresh_status
    [ -z "$NAV_QUICK_CMD_STATUS" ]
    run render_list 1
    [[ "$(_hdr)" != *":✓"* ]]
}

# Enter used to change nothing on screen, so a sent instruction looked lost
# (#147). The spinner is on the header from the moment the run starts.
@test "クイック指示を送った直後から終わるまで、見出し行の右端に : とスピナーが表示され、同時に 2 件なら件数が付く" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=slow
    quick_cmd_prompt 1 >/dev/null < <(printf 'first\n')
    [ "$NAV_QUICK_CMD_STATUS" = running ]
    run render_list 1
    _has_spin "$(_hdr)" $'\033'
    ! _has_spin "$(_hdr)" 2
    quick_cmd_prompt 1 >/dev/null < <(printf 'second\n')
    [ "$NAV_QUICK_CMD_RUNNING" -eq 2 ]
    run render_list 1
    _has_spin "$(_hdr)" 2
    # The mark is at the right end of the header, inside the list width.
    local plain
    _strip_ansi_into "$(_hdr)"
    plain="$NAV_STRIPPED"
    [ "$(LC_ALL=C.UTF-8 wc -m <<<"$plain")" -le "$TOWER_TERM_COLS" ]
    _has_spin "$plain" 2
    [[ "$plain" == *"  :"?*"2" ]]
    # Release both runs: the status turns into :✓.
    : >"$FAKE_LOG/go"
    local x
    for x in "$CLAUDE_TOWER_QUICK_CMD_DIR"/*; do
        for _ in $(seq 50); do [[ -f "$x/status" ]] && break; sleep 0.1; done
    done
    _quick_cmd_refresh_status
    [ "$NAV_QUICK_CMD_STATUS" = ok ]
}

@test "バックグラウンドの Claude はカーソル行のディレクトリで起動し、指示とカーソル行の情報を受け取る" {
    source "$NAV" 2>/dev/null || true
    _fixture
    quick_cmd_prompt 1 >/dev/null < <(printf 'すべてのセッションの名前を最新にして\n')
    _wait_run >/dev/null
    [ "$(cat "$FAKE_LOG/cwd")" = "$PROJ" ]
    [ "$(cat "$FAKE_LOG/stdin")" = "すべてのセッションの名前を最新にして" ]
    grep -q "Tower session id: tower_a" "$FAKE_LOG/args"
    grep -q "Shown as: ○ fix the login bug" "$FAKE_LOG/args"
    grep -q "Directory: $PROJ" "$FAKE_LOG/args"
}

@test "プロジェクト行では、そのプロジェクトのディレクトリで起動する" {
    source "$NAV" 2>/dev/null || true
    _fixture
    set_nav_selected "dir:$ALPHA"
    quick_cmd_prompt 0 >/dev/null < <(printf 'status of this project\n')
    _wait_run >/dev/null
    [ "$(cat "$FAKE_LOG/cwd")" = "$ALPHA" ]
    grep -q "Project row. Directory: $ALPHA" "$FAKE_LOG/args"
}

@test "バックグラウンドの Claude は Tower の CLI と読み取りだけを許可されて起動する" {
    source "$NAV" 2>/dev/null || true
    _fixture
    quick_cmd_prompt 1 >/dev/null < <(printf 'go\n')
    _wait_run >/dev/null
    local tower="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
    # Each flag is followed by its value(s) on the next line(s).
    grep -A1 -x -- "--permission-mode" "$FAKE_LOG/args" | grep -qx dontAsk
    grep -A1 -x -- "--tools" "$FAKE_LOG/args" | grep -qx "Bash,Read,Grep,Glob,Skill"
    # The Bash pre-approvals are the Tower CLI and nothing else.
    run grep '^Bash(' "$FAKE_LOG/args"
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "Bash($tower)" ]
    [ "${lines[1]}" = "Bash($tower *)" ]
    # No flag that would skip the checks.
    ! grep -q -- "--dangerously-skip-permissions\|bypassPermissions" "$FAKE_LOG/args"
}

@test "Esc・空の入力欄での Backspace・空の Enter では何も実行しない" {
    source "$NAV" 2>/dev/null || true
    _fixture
    quick_cmd_prompt 1 >/dev/null < <(printf 'abc\033')
    [ "$NAV_QUICK_CMD_PROMPT" -eq 0 ]
    quick_cmd_prompt 1 >/dev/null < <(printf '\177')
    [ "$NAV_QUICK_CMD_PROMPT" -eq 0 ]
    quick_cmd_prompt 1 >/dev/null < <(printf '   \n')
    [ "$NAV_QUICK_CMD_PROMPT" -eq 0 ]
    sleep 0.3
    [ ! -e "$FAKE_LOG/args" ]
    quick_cmd_list_runs
    [ "${#QUICK_CMD_IDS[@]}" -eq 0 ]
}

@test "Navigator が終了しても実行は続く" {
    source "$NAV" 2>/dev/null || true
    _fixture
    quick_cmd_prompt 1 >/dev/null < <(printf 'go\n')
    _wait_run >/dev/null
    local mine
    mine=$(ps -o sid= -p $$ | tr -d ' ')
    [ -s "$FAKE_LOG/sid" ]
    [ "$(cat "$FAKE_LOG/sid")" != "$mine" ]
}

@test "失敗した実行は記録され、見出し行の右端に :✗ が表示される" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=fail
    quick_cmd_prompt 1 >/dev/null < <(printf 'rename everything please\n')
    local d
    d=$(_wait_run)
    [ "$(cat "$d/prompt")" = "rename everything please" ]
    [[ "$(cat "$d/row")" == "tower_a"$'\t'*$'\t'"$PROJ" ]]
    [[ "$(cat "$d/started")" =~ ^[0-9]+$ ]]
    [[ "$(cat "$d/finished")" =~ ^[0-9]+$ ]]
    [ "$(cat "$d/exit")" = 1 ]
    grep -q boom "$d/output"
    [ "$(cat "$d/status")" = failed ]
    _quick_cmd_refresh_status
    [ "$NAV_QUICK_CMD_STATUS" = failed ]
    run render_list 1
    [[ "$(_hdr)" == *":✗"* ]]
    # No failure line at the bottom any more: the header is the one place.
    [[ "$output" != *"failed"* ]]
    [[ "$output" == *"j/k:nav"* ]]
}

# A denied call is a detour, not a failure: Claude often tries a read the
# fence refuses, then finishes another way (#142). Whether the instruction
# was carried out is what done says.
@test "拒否された操作があっても、Claude が指示を果たしたと報告した実行は成功として扱い、拒否を結果に書き添える" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=deny
    quick_cmd_prompt 1 >/dev/null < <(printf 'make a file\n')
    local d
    d=$(_wait_run)
    [ "$(cat "$d/exit")" = 0 ]
    [ "$(cat "$d/status")" = ok ]
    grep -q "reading the transcript was denied" "$d/output"
    grep -q "Denied:" "$d/output"
    grep -q "touch x" "$d/output"
}

@test "Claude が指示を果たせなかったと報告した実行は失敗として扱う" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=notdone
    quick_cmd_prompt 1 >/dev/null < <(printf 'make a file\n')
    local d
    d=$(_wait_run)
    [ "$(cat "$d/exit")" = 0 ]
    [ "$(cat "$d/status")" = failed ]
    grep -q "I did not try: writes are denied" "$d/output"
    # The schema that makes Claude say so is passed every time.
    grep -A1 -x -- "--json-schema" "$FAKE_LOG/args" | grep -q '"done"'
}

# "Rename every session" once renamed only the cursor row: the context said
# the row is "this session" so strongly that Claude narrowed to it (#142).
@test "カーソル行は指示がその行を指すときだけ使うと伝え、全体の操作に使う tower list --long を案内する" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=ok
    quick_cmd_prompt 1 >/dev/null < <(printf 'rename every session\n')
    _wait_run >/dev/null
    local ctx
    ctx=$(grep -A200 -x -- "--append-system-prompt" "$FAKE_LOG/args")
    [[ "$ctx" == *"only when the instruction points at it"* ]]
    [[ "$ctx" == *"list --long"* ]]
}

@test "Claude が指示を果たしたかを返さなかった実行は失敗として扱う" {
    source "$NAV" 2>/dev/null || true
    _fixture
    export FAKE_MODE=nodone
    quick_cmd_prompt 1 >/dev/null < <(printf 'make a file\n')
    local d
    d=$(_wait_run)
    [ "$(cat "$d/exit")" = 0 ]
    [ "$(cat "$d/status")" = failed ]
}

@test "結果を書かずに消えたプロセスの回は失敗になる" {
    source "$NAV" 2>/dev/null || true
    local d="$CLAUDE_TOWER_QUICK_CMD_DIR/20260101-000000-1"
    mkdir -p "$d"
    echo "gone" >"$d/prompt"
    echo 1 >"$d/started"
    # A pid that is not running.
    sleep 0 &
    local dead=$!
    wait "$dead"
    echo "$dead" >"$d/pid"
    quick_cmd_state 20260101-000000-1
    [ "$QUICK_CMD_STATE" = failed ]
}

@test "失敗の :✗ は入力欄を開くまで残り、開くと消える" {
    source "$NAV" 2>/dev/null || true
    _fixture
    _seed_run 20260101-000000-1 "broken one" failed 1767225600
    _quick_cmd_refresh_status
    [ "$NAV_QUICK_CMD_STATUS" = failed ]
    _quick_cmd_refresh_status
    [ "$NAV_QUICK_CMD_STATUS" = failed ]
    quick_cmd_prompt 1 >/dev/null < <(printf '\033')
    [ -z "$NAV_QUICK_CMD_STATUS" ]
    _quick_cmd_refresh_status
    [ -z "$NAV_QUICK_CMD_STATUS" ]
    run render_list 1
    [[ "$output" != *"✗"* ]]
}

# The list pane is 30% of the window, often under the 50-cell floor of
# _content_width; the mark must still sit on the header's one line. Cells
# are counted with wc -m under a UTF-8 locale (tmux draws ─ ⠋ ✗ in one cell).
@test "見出し行の印は、狭い一覧でもフォーカスが右にあっても 1 行に収まる" {
    source "$NAV" 2>/dev/null || true
    _fixture
    _seed_run 20260101-000000-1 "broken one" failed 1767225600
    _quick_cmd_refresh_status
    local cols focus plain
    for cols in 30 48 80; do
        for focus in list view; do
            set_nav_focus "$focus"
            TOWER_TERM_COLS=$cols
            _NAV_WIDTH_CACHE=""
            run render_list 1
            _strip_ansi_into "$(_hdr)"
            plain="$NAV_STRIPPED"
            [[ "$plain" == *":✗" ]]
            [ "$(LC_ALL=C.UTF-8 wc -m <<<"$plain")" -le "$cols" ]
        done
    done
}

@test "↑ と ↓ で過去の指示をたどり、状態と時刻が表示される" {
    source "$NAV" 2>/dev/null || true
    _fixture
    _seed_run 20260101-000000-1 "older ok" ok 1767225600
    _seed_run 20260101-000100-1 "newer failed" failed 1767225660
    local t
    printf -v t '%(%H:%M)T' 1767225660
    # ↑ then Esc: the frame drawn after ↑ shows the newer one with its tag.
    run quick_cmd_prompt 1 < <(printf '\033[A\033')
    [[ "$output" == *":newer failed▏  ✗ $t"* ]]
    # ↑ ↑ shows the older one; ↓ ↓ comes back to an empty line.
    run quick_cmd_prompt 1 < <(printf '\033[A\033[A\033')
    [[ "$output" == *":older ok▏  ✓"* ]]
    quick_cmd_prompt 1 >/dev/null < <(printf 'dra\033[A\033[A\033[B\033[B\n')
    # Back at the line being typed: Enter sends the draft.
    _wait_run >/dev/null
    [ "$(cat "$FAKE_LOG/stdin")" = "dra" ]
}

@test "履歴をたどる間は右ペインがその回の結果を表示し、閉じると戻る" {
    source "$NAV" 2>/dev/null || true
    _fixture
    _seed_run 20260101-000000-1 "broken one" failed 1767225600
    quick_cmd_prompt 1 >/dev/null < <(printf '\033[A\033')
    # ↑ pointed the view at the run, Esc gave it back to the row.
    [ "$(sed -n 1p "$VIEW_LOG")" = "run:20260101-000000-1" ]
    [ "$(tail -1 "$VIEW_LOG")" = "row" ]
    ! quick_cmd_view_run
    # What the view pane draws for that run.
    run bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/scripts/navigator-view.sh"
        show_quick_cmd_card 20260101-000000-1
    '
    [ "$status" -eq 0 ]
    [[ "$output" == *":broken one"* ]]
    [[ "$output" == *"✗ failed"* ]]
    [[ "$output" == *"fix the login bug"* ]]
    [[ "$output" == *"the reply to broken one"* ]]
}

@test "結果を表示したまま終了した Navigator の跡は、次の Navigator に残らない" {
    source "$NAV" 2>/dev/null || true
    _seed_run 20260101-000000-1 "broken one" failed 1767225600
    sleep 0 &
    local dead=$!
    wait "$dead"
    mkdir -p "$CLAUDE_TOWER_NAV_STATE_DIR"
    echo "$dead 20260101-000000-1" >"$QUICK_CMD_VIEW_FILE"
    # The view pane ignores a record whose list process is gone...
    ! quick_cmd_view_run
    # ...and a new list loop removes it before anything else.
    run sed -n '/^main_loop()/,/^}/p' "$PROJECT_ROOT/tmux-plugin/lib/nav/nav-loop.sh"
    [[ "$output" == *"claim_nav_state"*"quick_cmd_view_clear"*"build_session_list"* ]]
}

@test "記録は新しい順に 100 回分まで残る" {
    source "$NAV" 2>/dev/null || true
    _fixture
    local i
    for ((i = 0; i < 100; i++)); do
        _seed_run "$(printf '20250101-%06d-1' "$i")" "old $i" ok 1735689600
    done
    quick_cmd_prompt 1 >/dev/null < <(printf 'newest\n')
    _wait_run >/dev/null
    quick_cmd_list_runs
    [ "${#QUICK_CMD_IDS[@]}" -eq 100 ]
    [ ! -d "$CLAUDE_TOWER_QUICK_CMD_DIR/20250101-000000-1" ]
    [ -d "$CLAUDE_TOWER_QUICK_CMD_DIR/20250101-000001-1" ]
}

@test "\":q\" で Navigator が終了する" {
    source "$NAV" 2>/dev/null || true
    _fixture
    quick_cmd_prompt 1 >/dev/null < <(printf 'q\n')
    [ "$(cat "$FAKE_LOG/quit")" = QUIT ]
    sleep 0.3
    [ ! -e "$FAKE_LOG/args" ]
    quick_cmd_list_runs
    [ "${#QUICK_CMD_IDS[@]}" -eq 0 ]
    # Only the whole line is the command: "q something" is an instruction.
    rm -f "$FAKE_LOG/quit"
    quick_cmd_prompt 1 >/dev/null < <(printf 'q something\n')
    [ ! -e "$FAKE_LOG/quit" ]
    _wait_run >/dev/null
    [ "$(cat "$FAKE_LOG/stdin")" = "q something" ]
}

@test "一覧と各ビューの q では終了しない" {
    local s="$PROJECT_ROOT/tmux-plugin/scripts" l="$PROJECT_ROOT/tmux-plugin/lib/nav"
    # The list hands : to the prompt and has no q branch.
    grep -q 'quick_cmd_prompt "\$selected_index"' "$l/nav-loop.sh"
    run grep -nE '^\s+q( \| Q)?\)' "$l/nav-loop.sh" "$s/queue-view.sh" "$s/tail-view.sh" "$s/tile.sh"
    [ "$status" -ne 0 ]
    run grep -n 'quit_navigator' "$s/queue-view.sh" "$s/tail-view.sh" "$s/tile.sh"
    [ "$status" -ne 0 ]
}

@test "ヘルプが \":\" の使い方を示し、80×24 に収まる" {
    run bash -c '
        source "'"$NAV"'" 2>/dev/null
        clear() { :; }
        show_help </dev/null
    '
    [[ "$output" == *": text"* ]]
    [[ "$output" == *"↑/↓ history"* ]]
    [[ "$output" == *":q quit"* ]]
    [ "${#lines[@]}" -le 23 ]
    local l
    for l in "${lines[@]}"; do
        local plain
        plain=$(printf '%s' "$l" | sed 's/\x1b\[[0-9;]*m//g')
        [ "$(printf '%s' "$plain" | LC_ALL=C.UTF-8 wc -m)" -le 80 ]
    done
}
