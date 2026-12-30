#!/usr/bin/env bats
# Acceptance for 013-stop-done-sessions (#271): a done session's processes
# end, its row stays. Test names equal the scenario names in
# value/013-stop-done-sessions/acceptance/013-stop-done-sessions.feature.
# The program in the panes is tests/fixtures/fake-claude-idle.sh.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
WATCH="$PROJECT_ROOT/tmux-plugin/scripts/stop-watch.sh"
HOOK="$PROJECT_ROOT/tmux-plugin/scripts/session-hook.sh"
FAKE="$TEST_DIR/fixtures/fake-claude-idle.sh"
A="tower_aaaaaaaa-0000-4000-8000-0000000000a1"
B="tower_bbbbbbbb-0000-4000-8000-0000000000b2"
C="tower_cccccccc-0000-4000-8000-0000000000c3"

setup() {
    export CLAUDE_TOWER_STOP_DONE=1 CLAUDE_TOWER_STOP_QUIET=2 CLAUDE_TOWER_STOP_INTERVAL=1
    export CLAUDE_TOWER_NOTICE_INTERVAL=1
    F="$BATS_TEST_TMPDIR/fake"
    WORK="$BATS_TEST_TMPDIR/work"
    mkdir -p "$F" "$WORK"
    WORK=$(cd "$WORK" && pwd -P)
    export CLAUDE_TOWER_PROGRAM="$FAKE $F"
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    source_common
    setup_test_env
    unset TMUX TMUX_PANE
    _add "$A" "first"
}

teardown() {
    # The watcher leaves when the queue is gone.
    rm -rf "$TOWER_METADATA_DIR/rest"
    teardown_test_env
}

# Register session $1, named $2, with a transcript that last changed an hour ago.
_add() {
    create_mock_metadata "$1" "$2"
    touch -d '1 hour ago' "$(create_mock_jsonl s "${1#tower_}" "$WORK")"
}
_jsonl() { echo "$CLAUDE_PROJECTS_DIR/s/${1#tower_}.jsonl"; }

# Session $1 runs, its program showing $2.
_run() {
    printf '%s' "${2:-}" >"$F/show"
    session_tmux new-session -d -s "$1" -x 120 -y 20 -c "$WORK" "'$FAKE' '$F' --resume ${1#tower_}"
    local i
    for ((i = 0; i < 50; i++)); do
        [[ -n "$(session_tmux capture-pane -p -t "=$1:" | tr -d '[:space:]')" ]] && return 0
        sleep 0.1
    done
}
_show() {
    printf '%s' "$1" >"$F/show"
    sleep 1
}
_runs() { session_tmux has-session -t "=$1" 2>/dev/null; }
_gone() {
    local i
    for ((i = 0; i < ${2:-12} * 10; i++)); do
        _runs "$1" || return 0
        sleep 0.1
    done
    echo "still running: $1, held: $(cat "$TOWER_METADATA_DIR/rest/$1" 2>/dev/null)"
    session_tmux capture-pane -p -t "=$1:"
    return 1
}
_done() { "$T" done --session "$1" --summary "purpose, result" >/dev/null 2>&1; }
# Marked done an hour ago, before the session last started when $2 = reopened.
_mark() {
    mark_session_done "$1" "purpose, result" "$(_jsonl "$1")"
    [[ "${2:-}" == reopened ]] && touch -d '1 hour ago' "$TOWER_METADATA_DIR/$1.done"
    return 0
}
_check() {
    build_live_id_map
    stop_check "$@"
    echo "kind=[$STOP_KIND] why=[$STOP_WHY]"
}
_hook() { CLAUDE_TOWER_SESSION_ID="$1" "$HOOK" turn-end <<<"$2"; }
_field() { "$T" list --json --id "$1" 2>/dev/null | grep -o "\"$2\":\"[^\"]*\"\|\"$2\":[a-z0-9]*"; }

@test "完了の印が付くと、プロセスだけが止まり、印・要約・会話・グループは残る" {
    _run "$A"
    "$T" group new "G" --conductor "$A" >/dev/null 2>&1
    pid=$(session_tmux display-message -p -t "=$A:" '#{pane_pid}')
    # In $(...): the watcher must not keep its caller waiting.
    SECONDS=0
    out=$("$T" done --session "$A" --summary "it is finished" 2>/dev/null)
    ((SECONDS < 5))
    [ "$out" = "$A" ]
    _gone "$A"
    run ! kill -0 "$pid"
    [ "$("$T" list --done)" = "$A" ]
    [ "$("$T" done --show --session "$A")" = "it is finished" ]
    [ "$(_field "$A" state)" = '"state":"dormant"' ]
    [ "$(_field "$A" group)" = '"group":"G"' ]
    [ -s "$(_jsonl "$A")" ]
    grep -q "\"id\":\"$A\",\"ev\":\"stopped\"" "$TOWER_METADATA_DIR"/events/*.jsonl
    [ ! -e "$TOWER_METADATA_DIR/rest/$A" ]
    source "$PROJECT_ROOT/tmux-plugin/lib/nav/nav-tabs.sh"
    nav_row_tab_for "$A" dormant
    [ "$NAV_ROW_TAB" = "done" ]
}

@test "応答の途中と、変化があった直後は止まらず、理由も表示されない" {
    _run "$A" turn
    _mark "$A"
    [[ "$(_check "$A")" == "kind=[turn]"* ]]
    [[ "$(_check "$A" now)" == "kind=[turn]"* ]]
    # Long thinking shows no token count, and a hook's word on it gets old.
    _show thinking
    [[ "$(_check "$A" now)" == "kind=[turn]"* ]]
    _show ""
    hook_state_write "$A" working "$(($(date +%s) - 3600)).000"
    [[ "$(_check "$A" now)" == "kind=[turn]"* ]]
    hook_state_clear "$A"
    touch "$(_jsonl "$A")"
    [ "$(CLAUDE_TOWER_STOP_QUIET=60; _check "$A")" = "kind=[quiet] why=[]" ]
    [ "$(CLAUDE_TOWER_STOP_QUIET=60; _check "$A" now)" = "kind=[] why=[]" ]
    # What the watcher writes down for it is no reason at all.
    _show turn
    _done "$A"
    sleep 3
    _runs "$A"
    [ "$(_field "$A" held)" = '"held":""' ]
}

@test "バックグラウンドの処理がある間は止まらず、終わると止まる" {
    why="a background task has not finished"
    _run "$A" shell
    _done "$A"
    sleep 4
    _runs "$A"
    [ "$(_field "$A" held)" = "\"held\":\"$why\"" ]
    _show mcp
    [ "$(_check "$A" now)" = "kind=[held] why=[$why]" ]
    _show ""
    _gone "$A"

    # The screen says nothing, but a process or the hook does.
    touch "$F/child"
    _add "$B" "second"
    _run "$B"
    _mark "$B"
    sleep 0.5
    [ "$(_check "$B" now)" = "kind=[held] why=[$why]" ]
    rm "$F/child"
    _add "$C" "third"
    _run "$C"
    _mark "$C"
    _hook "$C" '{"background_tasks":[{"id":"x","type":"shell"}],"session_crons":[]}'
    [ "$(_check "$C" now)" = "kind=[held] why=[$why]" ]
    _hook "$C" '{"background_tasks":[],"session_crons":[]}'
    [ "$(_check "$C" now)" = "kind=[] why=[]" ]
}

@test "質問が画面に出ている間は止まらない" {
    _run "$A" ask
    _mark "$A"
    [ "$(_check "$A" now)" = "kind=[held] why=[a question on its screen waits for your answer]" ]
}

@test "予約が残っている間は止まらない" {
    _run "$A"
    _mark "$A"
    _hook "$A" '{"background_tasks":[],"session_crons":[{"id":"1"}]}'
    [ "$(_check "$A" now)" = "kind=[held] why=[a scheduled prompt or a watch is still set]" ]
    # An interrupted turn says nothing about them: the transcript decides.
    sleep 0.01
    CLAUDE_TOWER_SESSION_ID="$A" "$HOOK" interrupted <<<'{}'
    [ "$(_check "$A" now)" = "kind=[] why=[]" ]
}

_use() { printf '{"message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]},"type":"assistant","timestamp":"%s"}\n' "$1" "$2" "$3" "${4:-2026-01-01T00:00:00.000Z}"; }

@test "フックの記録がなければ、会話の記録にある予約と watch で判定する" {
    f="$BATS_TEST_TMPDIR/t.jsonl"
    _is() {
        transcript_schedules_set "$f"
        [ "$SCHEDULED" = "$1" ]
    }
    printf '{"attachment":{"entries":[{"name":"CronCreate"}]}}\n{"toolUseId":"t0","name":"CronCreate"}\n{"text":"{\\"type\\":\\"tool_use\\",\\"id\\":\\"x\\",\\"name\\":\\"CronCreate\\"}"}\n' >"$f"
    _is 0
    _use t1 CronCreate '{}' >>"$f"
    _is 1
    # The same call written twice is one; one deletion settles it.
    _use t1 CronCreate '{}' >>"$f"
    _use t2 CronDelete '{}' >>"$f"
    _is 0
    now=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
    _use t3 ScheduleWakeup '{"delaySeconds":1200,"prompt":"x"}' >>"$f"
    _is 0
    _use t4 ScheduleWakeup '{"delaySeconds":1200,"prompt":"x"}' "$now" >>"$f"
    _is 1
    _use t5 ScheduleWakeup '{"stop":true}' "$now" >>"$f"
    _is 0
    # A deletion of nothing does not hide the next schedule.
    _use t51 CronDelete '{}' >>"$f"
    _use t52 CronCreate '{}' >>"$f"
    _is 1
    _use t53 CronDelete '{}' >>"$f"
    _is 0
    # A watch belongs to one artifact, named by its id or a link.
    a=11111111-0000-4000-8000-000000000001 b=22222222-0000-4000-8000-000000000002
    _use t6 mcp__artifacts__watch "{\"slug\":\"https://x.test/$a\"}" >>"$f"
    _use t61 mcp__artifacts__watch "{\"slug\":\"$a\"}" >>"$f"
    _is 1
    _use t62 mcp__artifacts__unwatch "{\"slug\":\"$b\"}" >>"$f"
    _is 1
    _use t7 mcp__artifacts__unwatch "{\"slug\":\"$a\"}" >>"$f"
    _is 0
    _run "$A"
    _use t8 CronCreate '{}' >>"$(_jsonl "$A")"
    _mark "$A"
    [ "$(_check "$A" now)" = "kind=[held] why=[a scheduled prompt or a watch is still set]" ]
}

@test "送信していない文がある間と、端末で開いている間は止まらない" {
    _run "$A" typed
    _mark "$A"
    [ "$(_check "$A" now)" = "kind=[held] why=[its input holds text that was not sent]" ]
    _show stash
    [ "$(_check "$A" now)" = "kind=[held] why=[its input holds text that was not sent]" ]
    _show ""
    [ "$(_check "$A" now)" = "kind=[] why=[]" ]
    nav_tmux new-session -d -s viewer -x 120 -y 20 "TMUX= tmux -L '$TOWER_SESSION_SOCKET' attach -t '=$A'"
    for i in {1..50}; do
        [ "$(session_tmux display-message -p -t "=$A:" '#{session_attached}')" = 1 ] && break
        sleep 0.1
    done
    [ "$(_check "$A" now)" = "kind=[held] why=[a terminal has it open]" ]
    # The quiet minute starts when the terminal leaves, not when it came.
    mkdir -p "$TOWER_METADATA_DIR/locks"
    touch -d '1 hour ago' "$TOWER_METADATA_DIR/locks/$A"
    run ! session_stop "$A" now
    (($(date +%s) - $(stat -c %Y "$TOWER_METADATA_DIR/locks/$A") < 60))
}

@test "画面を読めないときと、再開できないときは止まらない" {
    _run "$A" blank
    _mark "$A"
    [ "$(_check "$A" now)" = "kind=[held] why=[Tower cannot read its screen]" ]
    _show ""
    sed -i "s#$WORK#/nowhere/at/all#" "$(_jsonl "$A")"
    [ "$(_check "$A" now)" = "kind=[never] why=[it could not be reopened: its transcript or directory is gone]" ]
    rm "$(_jsonl "$A")"
    [[ "$(_check "$A" now)" == "kind=[never]"* ]]
    # claude ended and something else runs in its shell: not ours to judge.
    _add "$B" "second"
    session_tmux new-session -d -s "$B" -x 120 -y 20 -c "$WORK" "printf '──\n❯\\302\\240\n──\n'; sleep 100; true"
    screen_once_shown "$B" "❯" >/dev/null
    _mark "$B"
    [ "$(_check "$B" now)" = "kind=[held] why=[Tower cannot read its screen]" ]
}

@test "完了のあとに再開したセッションは、30 分は止まらない" {
    _run "$A"
    _mark "$A" reopened
    sleep 3
    [ "$(_check "$A")" = "kind=[quiet] why=[]" ]
    STOP_REOPENED_QUIET=1
    [ "$(_check "$A")" = "kind=[] why=[]" ]
}

@test "tmux に接続できないときは、停止の対象の記録が残る" {
    _mark "$A"
    mkdir -p "$TOWER_METADATA_DIR/rest"
    echo >"$TOWER_METADATA_DIR/rest/$A"
    run timeout 10 "$WATCH"
    [ "$status" -eq 0 ]
    [ -e "$TOWER_METADATA_DIR/rest/$A" ]
    # Reachable, and the session is not there: nothing to stop any more.
    session_tmux new-session -d -s other "sleep 60"
    run timeout 10 "$WATCH"
    [ ! -e "$TOWER_METADATA_DIR/rest/$A" ]
}

@test "要約のカードに、動いている理由か、止まっていることが 1 行で表示される" {
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-view.sh"
    set +e
    clear() { :; }
    _run "$A"
    _mark "$A"
    [[ "$(show_done_card "$A")" == *"Still running: Tower does not stop it by itself (tower stop --done does)"* ]]
    done_card_key_set "$A"
    key="$DONE_KEY"
    rest_write "$A" "a background task has not finished"
    [[ "$(show_done_card "$A")" == *"  Still running: a background task has not finished"$'\n'*"i / Enter"* ]]
    done_card_key_set "$A"
    [ "$DONE_KEY" != "$key" ]
    rest_write "$A" ""
    out=$(show_done_card "$A")
    [[ "$out" != *"Still running"* && "$out" != *"Stopped"* && "$out" == *"purpose, result"* ]]
    done_card_key_set "$A"
    key="$DONE_KEY"
    session_tmux kill-session -t "=$A"
    [[ "$(show_done_card "$A")" == *"  Stopped. Opening it continues the conversation."* ]]
    done_card_key_set "$A"
    [ "$DONE_KEY" != "$key" ]
    # While claude has not gone yet it looks like one outside Tower: the card
    # must not stay that way.
    get_display_state() { echo external; }
    show_done_card "$A" >/dev/null
    [ "$DONE_CARD_LINE" = "It runs outside Tower." ]
    unset -f get_display_state
    source "$PROJECT_ROOT/tmux-plugin/lib/claude-sessions.sh"
    done_card_key_set "$A"
    [[ "$DONE_KEY" == *"Stopped. Opening"* ]]
    rm "$(_jsonl "$A")"
    out=$(show_done_card "$A")
    [[ "$out" == *"Stopped. It cannot be reopened"*"D: delete it"* && "$out" != *"Enter: open"* ]]
}

@test "delete: the reason is folded inside the box, and only what would be lost is named" {
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
    set +e
    _run "$A"
    _mark "$A"
    TOWER_TERM_COLS=36
    rest_write "$A" "a question on its screen waits for your answer"
    out=$(confirm_delete_selected "$A" <<<n)
    [[ "$out" == *"│ Still running: a question on its"*$'\n'"│ screen waits for your answer"*"Confirm?"* ]]
    rest_write "$A" "Tower cannot read its screen"
    out=$(confirm_delete_selected "$A" <<<n)
    [[ "$out" == *"Confirm?"* && "$out" != *"Still running"* ]]
}

@test "止めたセッションを Enter で開くと、同じ会話が再開し、完了の印が残る" {
    _mark "$A"
    unset TOWER_TERM_COLS TOWER_TERM_LINES
    nav_tmux new-session -d -s "$TOWER_NAV_SESSION" -x 90 -y 30 "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
    for i in {1..80}; do
        [[ "$(nav_tmux capture-pane -p -t "=$TOWER_NAV_SESSION:")" == *"✔ first"* ]] && break
        sleep 0.1
    done
    nav_tmux send-keys -t "=$TOWER_NAV_SESSION:" j
    sleep 0.5
    nav_tmux send-keys -t "=$TOWER_NAV_SESSION:" Enter
    for i in {1..150}; do
        grep -q "start .*--resume ${A#tower_}" "$F/log" 2>/dev/null && break
        sleep 0.1
    done
    grep -q "start .*--resume ${A#tower_}" "$F/log"
    is_session_done "$A"
    [ -e "$TOWER_METADATA_DIR/rest/$A" ]
}

@test "止めたセッションに送ると、再開してから文が届き、完了の印が外れる" {
    _mark "$A"
    run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 0 ]
    [ "$output" = "$A" ]
    [[ "$stderr" == *"Starting"*"again"* ]]
    sleep 1
    grep -q "start .*--resume ${A#tower_}" "$F/log"
    [ "$(grep -c "box:one more thing" "$F/log")" = 1 ]
    ! is_session_done "$A"
    _runs "$A"
}

@test "要約から再開するかの確認では、全文での再開を選んで続ける" {
    _mark "$A"
    printf 'resume' >"$F/show"
    run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 0 ]
    sleep 1
    cat "$F/log"
    [[ "$(cat "$F/log")" == *"chose 2"*"box:one more thing"* ]]
}

@test "再開のあとに質問が出るか、入力欄が出なければ、文を入力せずに失敗を返す" {
    _mark "$A"
    printf 'ask' >"$F/show"
    run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"it shows a question"*"Nothing was typed"*"then send again"* ]]
    _runs "$A"
    is_session_done "$A"
    ! grep -q "one more" "$F/log"
    session_tmux kill-session -t "=$A"
    printf 'blank' >"$F/show"
    CLAUDE_TOWER_SEND_START_TIMEOUT=3 run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"did not appear within 3 seconds"* ]]
    ! grep -q "one more" "$F/log"
    # Sent again as told, it still waits for the input.
    CLAUDE_TOWER_SEND_START_TIMEOUT=3 run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 1 ]
    ! grep -q "one more" "$F/log"
    is_session_done "$A"
}

@test "完了の印のない休眠のセッションに送ると、従来どおり断られる" {
    run --separate-stderr "$T" send "$A" "hello"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"tower restore"* ]]
    ! _runs "$A"
}

@test "stop: a first prompt of several lines does not hide the claude it was given to" {
    # What keeps running after its pane is gone counts as not stopped yet.
    cat >"$F/late.sh" <<'SH'
trap 'sleep 2; exit' HUP
printf '\n──\n\033[39m❯\302\240\n──\n  mode'
while :; do sleep 0.1; done
SH
    session_tmux new-session -d -s "$A" -x 120 -y 20 -c "$WORK" "exec bash '$F/late.sh' --session-id ${A#tower_} 'do  this
   and that

 then '"
    screen_once_shown "$A" "❯" >/dev/null
    pid=$(session_tmux display-message -p -t "=$A:" '#{pane_pid}')
    _mark "$A"
    build_live_id_map
    session_stop "$A" now
    run ! kill -0 "$pid"
}

@test "stop: a mark taken off while the lock was waited for stops nothing" {
    _run "$A"
    _mark "$A"
    build_live_id_map
    clear_session_done "$A"
    run session_stop "$A" now
    [ "$status" -eq 1 ]
    _runs "$A"
    # Sent to a moment ago, still done (/safe-close): the screen may lag.
    _mark "$A"
    session_lock "$A" 0
    session_touch "$A"
    session_unlock
    # The check takes seconds under bats' trap on every command: hold the time.
    touch -d '+1 minute' "$TOWER_METADATA_DIR/locks/$A"
    [ "$(_check "$A" now)" = "kind=[quiet] why=[]" ]
    touch -d '1 minute ago' "$TOWER_METADATA_DIR/locks/$A"
    [ "$(_check "$A" now)" = "kind=[] why=[]" ]
}

@test "send: a session that is still coming up is waited for, not typed into" {
    _run "$A" blank
    _mark "$A"
    session_open_begin "$A"
    (sleep 3; : >"$F/show") 3>&- &
    run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 0 ]
    sleep 1
    grep -q "box:one more thing" "$F/log"
}

@test "停止と送信が重なると、停止が終わってから再開して届く" {
    _run "$A"
    _mark "$A"
    # A stop under way: it holds the lock, and ends the session late.
    (
        session_lock "$A" 1
        touch "$F/locked"
        sleep 2 7>&-
        session_tmux kill-session -t "=$A" 7>&-
    ) 3>&- &
    while [[ ! -e "$F/locked" ]]; do sleep 0.05; done
    run --separate-stderr "$T" send "$A" "one more thing"
    [ "$status" -eq 0 ]
    sleep 1
    [[ "$(cat "$F/log")" == *"start "*"start "*"box:one more thing"* ]]
    # And a stop does not begin while something is being sent.
    session_lock "$A" 1
    _mark "$A"
    run "$T" stop "$A" 7>&-
    [[ "$output" == later* ]]
    _runs "$A"
    session_unlock
}

@test "まとめて再開する操作は、完了のセッションを除き、除いた数を示す" {
    _add "$B" "second"
    _mark "$A"
    [ "$("$T" list --state dormant --not-done)" = "$B" ]
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
    set +e
    signal_view_update() { :; }
    _settle_after_change() { :; }
    render_list() { :; }
    _nav_hint() { :; }
    started=()
    _start_one_session() { started+=("$1"); }
    SESSION_IDS=("dir:$WORK" "$A" "$B")
    SESSION_DIRS=("$WORK" "$WORK" "$WORK")
    NAV_LAID_OUT=0
    NAV_FOOT_MSG=""
    set_nav_selected "dir:$WORK"
    start_under_cursor "dir:$WORK"
    [ "${started[*]}" = "$B" ]
    [ "$NAV_FOOT_MSG" = "Started 1 session(s), 1 done left stopped" ]
    _mark "$B"
    started=()
    start_under_cursor "dir:$WORK"
    [ "${#started[@]}" = 0 ]
    [ "$NAV_FOOT_MSG" = "Only done sessions are dormant here; r skips them, Enter on a ✔ row opens it" ]
    # A failure does not hide the count.
    clear_session_done "$B"
    _start_one_session() { return 1; }
    start_under_cursor "dir:$WORK"
    [ "$NAV_FOOT_MSG" = "Started 0, 1 failed, 1 done left stopped" ]
    _start_one_session() { started+=("$1"); }
    # One row named by the cursor starts, done or not.
    set_nav_selected "$A"
    start_under_cursor "$A"
    [ "${started[*]}" = "$A" ]
}

@test "止まっている指揮者への完了の知らせは残り、再開して指示を受けたあとに届く" {
    _add "$B" "child"
    "$T" group new "G" --conductor "$A" >/dev/null 2>&1
    "$T" group join "G" --session "$B" 2>/dev/null
    _mark "$A"
    _run "$B"
    _done "$B"
    _gone "$B"
    sleep 1
    grep -q "$B" "$TOWER_METADATA_DIR"/g_*.notices
    "$T" send "$A" "go on" >/dev/null 2>&1
    for i in {1..100}; do
        grep -q "is done" "$F/log" && break
        sleep 0.1
    done
    [[ "$(cat "$F/log")" == *"box:go on"*"Session \"child\" in group \"G\" is done"* ]]
}

@test "導入の前に完了したものは自動では止まらず、tower stop で待たずに止まる" {
    _add "$B" "second"
    _run "$A"
    _run "$B"
    _mark "$A"
    _mark "$B"
    run timeout 5 "$WATCH"
    [ "$status" -eq 0 ]
    _runs "$A"
    session_tmux new-window -d -t "=$B:" "sleep 60"
    CLAUDE_TOWER_STOP_QUIET=600 run --separate-stderr "$T" stop --done
    [ "$status" -eq 0 ]
    [[ "$output" == *"stopped"$'\t'"$A"$'\t'"first"$'\t'* ]]
    [[ "$output" == *"later"$'\t'"$B"$'\t'"second"$'\t'"it has another pane or window"* ]]
    ! _runs "$A"
    [ -e "$TOWER_METADATA_DIR/rest/$B" ]
}

@test "--dry-run は一覧を出力するだけで、何も止めず、記録しない" {
    _add "$B" "second"
    _add "$C" "third"
    _run "$A"
    _run "$B"
    _run "$C"
    session_tmux new-window -d -t "=$A:" "sleep 60"
    for id in "$A" "$B" "$C"; do _mark "$id"; done
    rm "$(_jsonl "$C")"
    run --separate-stderr "$T" stop --done --dry-run
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "would-stop"$'\t'"$B"$'\t'"second"$'\t' ]
    [ "${lines[1]}" = "later"$'\t'"$A"$'\t'"first"$'\t'"it has another pane or window" ]
    [[ "${lines[2]}" == "kept"$'\t'"$C"* ]]
    for id in "$A" "$B" "$C"; do _runs "$id"; done
    [ -z "$(ls "$TOWER_METADATA_DIR/rest" 2>/dev/null)" ]
}

@test "完了の印がないものと、登録のないものは、理由を表示して止めない" {
    _run "$A"
    run --separate-stderr "$T" stop "$A" "$B"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"not done: $A"*"not registered: $B"* ]]
    _runs "$A"
    run "$T" stop
    [ "$status" -eq 2 ]
}

@test "設定で無効にすると、完了の印を付けても止まらない" {
    _run "$A"
    export CLAUDE_TOWER_STOP_DONE=0
    _done "$A"
    [ ! -e "$TOWER_METADATA_DIR/rest/$A" ]
    is_session_done "$A"
}
