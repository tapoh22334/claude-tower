#!/usr/bin/env bats
# Acceptance scenarios of the session record (#242). Each @test is named after
# its scenario in the feature file kept with the design.

bats_require_minimum_version 1.5.0
load 'test_helper'

UUID="66666666-6666-4666-8666-666666666666"
ID="tower_$UUID"
SCRIPTS="$PROJECT_ROOT/tmux-plugin/scripts"

setup() {
    source_common
    setup_test_env
    export CLAUDE_LIVE_SESSIONS_DIR="${BATS_TEST_TMPDIR}/live-sessions"
    export WORK="$BATS_TEST_TMPDIR/work"
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR" "$WORK" "$BATS_TEST_TMPDIR/bin"
    unset CLAUDECODE CLAUDE_TOWER_SENDER CLAUDE_TOWER_SESSION_ID
}

teardown() {
    teardown_test_env
}

hook() {
    # A session Tower knows, unless the id or the registry is the broken part.
    if [[ "$ID" == tower_* && -d "$CLAUDE_TOWER_METADATA_DIR" ]]; then : >>"$CLAUDE_TOWER_METADATA_DIR/$ID.meta"; fi
    printf '%s' "${2:-}" | CLAUDE_TOWER_SESSION_ID="$ID" "$SCRIPTS/session-hook.sh" "$1"
}
prompt() { hook prompt "{\"session_id\":\"$UUID\",\"prompt\":\"$1\"}"; }
log() { cat "$CLAUDE_TOWER_METADATA_DIR"/events/events-*.jsonl 2>/dev/null; }
# The key's value on each line, "-" where it is absent. The Docker image has no python3 or jq.
field() {
    local line out=""
    while IFS= read -r line; do
        [[ "$line" =~ \"$1\":\"?([^\",}]*) ]] && out+=" ${BASH_REMATCH[1]}" || out+=" -"
    done < <(log)
    echo "${out# }"
}

# start PROGRAM: what Tower does with tmux to start a session with it.
start() {
    env CLAUDE_TOWER_PROGRAM="$1" bash -c '
        source "$0/tmux-plugin/lib/common.sh"; set +e
        session_tmux() { case "$1" in has-session) return 1 ;; *) echo "tmux $*" ;; esac; }
        _wait_for_shell_ready() { :; }
        handle_success() { :; }
        TOWER_TRUST_WATCH=true
        start_claude_session "$1" "$2" new' "$PROJECT_ROOT" "$ID" "$WORK"
}

@test "起動のコマンドに設定のファイルが付き、一覧に project と hooks が出る" {
    printf '#!/usr/bin/env bash\nsleep 30\n' >"$BATS_TEST_TMPDIR/bin/claude"
    chmod +x "$BATS_TEST_TMPDIR/bin/claude"
    run start "$BATS_TEST_TMPDIR/bin/claude"
    [[ "$output" == *"new-session"*"-e CLAUDE_TOWER_SESSION_ID=$ID"* ]]
    [[ "$output" == *"/bin/claude --settings $CLAUDE_TOWER_METADATA_DIR/session-hooks.json --session-id $UUID"* ]]

    git init -q "$WORK/repo" && git -C "$WORK/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
    git -C "$WORK/repo" worktree add -q "$WORK/wt" 2>/dev/null
    save_metadata "$ID" "" "$WORK/wt"
    session_tmux new-session -d -s "$ID" "sleep 30"
    run "$SCRIPTS/session-list.sh" --json
    [[ "$output" == *'"hooks":false'* ]]
    prompt go
    run "$SCRIPTS/session-list.sh" --json
    [[ "$output" == *'"hooks":true'* ]]
    [[ "$output" == *"\"project\":\"$(cd "$WORK/repo" && pwd -P)\""* ]]
}

@test "記録は 1 行 512 バイト以下の JSON で、指示・要約・名前を含まず、24 か月より古い月は消える" {
    command -v python3 >/dev/null || skip "python3 is not installed"
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/events"
    local old kept
    old="events-$(date -d "$(date +%Y-%m-01) -26 months" +%Y-%m).jsonl"
    kept="events-$(date -d "$(date +%Y-%m-01) -23 months" +%Y-%m).jsonl"
    : >"$CLAUDE_TOWER_METADATA_DIR/events/$old"
    : >"$CLAUDE_TOWER_METADATA_DIR/events/$kept"
    save_metadata "$ID" "MARKER name" "$WORK"
    hook started "{\"session_id\":\"$UUID\",\"source\":\"startup\"}"
    prompt "MARKER prompt"
    hook asks '{"tool_input":{"command":"MARKER"}}'
    hook turn-end '{"last_assistant_message":"MARKER","background_tasks":[]}'
    "$SCRIPTS/session-done.sh" --summary "MARKER summary" --session "$ID" >/dev/null 2>&1
    delete_session "$ID" force >/dev/null
    run ! grep -r MARKER "$CLAUDE_TOWER_METADATA_DIR/events" "$CLAUDE_TOWER_METADATA_DIR/state"
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/events/$old" ]
    [ -e "$CLAUDE_TOWER_METADATA_DIR/events/$kept" ]
    log | python3 -c '
import json, sys
lines = sys.stdin.buffer.read().splitlines(keepends=True)
assert len(lines) == 7, lines
for l in lines:
    assert len(l) <= 512 and l.endswith(b"\n")
    e = json.loads(l)
    assert e["v"] == 1 and isinstance(e["ts"], (int, float)) and e["id"] and e["ev"] and e["src"] in ("hook", "tower")'
}

@test "/clear と復元のあとも、同じ Tower のセッションの id で記録が続く" {
    save_metadata "$ID" "" "$WORK"
    hook started "{\"session_id\":\"$UUID\",\"source\":\"startup\"}"
    hook ended '{"reason":"clear"}'
    hook started '{"session_id":"77777777-7777-4777-8777-777777777777","source":"clear"}'
    hook ended '{"reason":"prompt_input_exit"}'
    hook started '{"session_id":"77777777-7777-4777-8777-777777777777","source":"resume"}'
    [ "$(field ev)" = "created run run end run" ]
    [ "$(field why)" = "- start clear - resume" ]
    [ "$(field id | tr ' ' '\n' | sort -u)" = "$ID" ]
}

@test "本人・ほかのセッション・自動の入力が、別の送信元として記録される" {
    # A real pane, so tower send marks the sender the way it does for real;
    # the hook then runs as Claude would run it.
    save_metadata "$ID" "" "$WORK"
    session_tmux new-session -d -s "$ID" "cat"
    export CLAUDE_TOWER_SEND_ENTER_DELAY=0
    prompt typed
    CLAUDE_TOWER_SESSION_ID=tower_peer "$SCRIPTS/session-send.sh" "$ID" hello >/dev/null 2>&1
    prompt hello
    "$SCRIPTS/session-send.sh" "$ID" hello >/dev/null 2>&1
    prompt hello
    CLAUDE_TOWER_SENDER=session "$SCRIPTS/session-send.sh" "$ID" notice >/dev/null 2>&1
    prompt notice
    prompt '<task-notification>\n<task-id>x'
    [ "$(field from)" = "- owner session owner session auto" ]
    [ "$(field peer)" = "- - tower_peer - - -" ]
    # The two callers that say who is asking.
    grep -q 'CLAUDE_TOWER_SENDER=session .*session-send.sh' "$PROJECT_ROOT/tmux-plugin/lib/group-notices.sh"
    grep -q 'export CLAUDE_TOWER_SENDER=owner' "$SCRIPTS/quick-cmd-exec.sh"
}

@test "条件を満たさないプログラムでは、起動のコマンドが変わらず、画面から判定される" {
    run start "sleep 30"
    [[ "$output" == *"$(command -v sleep) 30 --session-id $UUID"* ]]
    [[ "$output" != *--settings* ]]
    run start "/opt/x/claude --settings /my.json"
    [[ "$output" == *"/opt/x/claude --settings /my.json --session-id $UUID"* ]]
    CLAUDE_TOWER_HOOKS=0 run start /opt/x/claude
    [[ "$output" == *"/opt/x/claude --session-id $UUID"* ]]
    # A registry nothing can be written to.
    CLAUDE_TOWER_METADATA_DIR=/proc/nowhere run start /opt/x/claude
    [[ "$output" == *"/opt/x/claude --session-id $UUID"* ]]
    save_metadata "$ID" "" "$WORK"
    session_tmux new-session -d -s "$ID" "sleep 30"
    [[ "$("$SCRIPTS/session-list.sh" --json)" == *'"hooks":false'* ]]
}

@test "受け口は、壊れた入力や書けない置き場でも、何も出力せず 0 で終わる" {
    local arg big
    big="{\"prompt\":\"$(head -c 1000000 /dev/zero | tr '\0' a)\"}"
    _quiet() { run --separate-stderr hook "$@"; [ "$status" -eq 0 ] && [ -z "$output$stderr" ]; }
    for arg in started prompt turn-end interrupted asks ended unknown ""; do
        _quiet "$arg" ""
        _quiet "$arg" '{"session_id":"66'
        _quiet "$arg" 'not json at all'
    done
    _quiet prompt "$big"
    [[ "$(log | tail -n 1)" == *'"ev":"input"'* ]]
    ID="" _quiet prompt '{"prompt":"x"}'
    ID="../../x" _quiet prompt '{"prompt":"x"}'
    CLAUDE_TOWER_METADATA_DIR=/proc/nowhere _quiet prompt '{"prompt":"x"}'
    run bash -c 'CLAUDE_TOWER_SESSION_ID=x "$0" prompt </dev/null 2>&1' "$SCRIPTS/session-hook.sh"
    [ "$status" -eq 0 ] && [ -z "$output" ]
}

@test "ずれたフックの記録は使われず、画面からの判定に戻る" {
    create_mock_metadata "$ID"
    local jsonl now busy idle
    jsonl=$(create_mock_jsonl s "$UUID" "$CLAUDE_TOWER_TEST_ROOT")
    jsonl=$(find_session_jsonl "$UUID")
    now=$(date +%s)
    busy=$(cat "$BATS_TEST_DIRNAME/fixtures/panes/main-working-no-agent.txt")
    idle=$(sed 's/ · [0-9]* shells\{0,1\}//' "$BATS_TEST_DIRNAME/fixtures/panes/background-shell-only.txt")
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/state"
    # check STATE AGE_OF_RECORD AGE_OF_TRANSCRIPT PANE EXPECTED
    check() {
        echo "$1 $((now - $2)).000" >"$CLAUDE_TOWER_METADATA_DIR/state/$ID"
        touch -d "@$((now - $3))" "$jsonl"
        TOWER_MEMO=()
        session_attention "$ID" active "$4"
        [ "$ATTENTION" = "$5" ] || { echo "$*: got $ATTENTION"; return 1; }
    }
    # Stale: the screen decides.
    check working 700 700 "$idle" needs_reply
    check needs_reply 300 100 "$busy" working
    check background 700 700 "$idle" needs_reply
    check background 300 100 "$idle" needs_reply
    check needs_approval 5 5 "$idle" needs_reply
    check nonsense 5 5 "$idle" needs_reply
    # Fresh: the record decides.
    check working 5 5 "$idle" working
    check working 700 100 "$idle" working
    check needs_reply 5000 5000 "$idle" needs_reply
    check background 300 300 "$idle" background
    # A screen at work wins over the end of a turn: /compact runs after one.
    check needs_reply 5 5 "$busy" working
    # A prompt on the screen always needs the person.
    check working 5 5 "$(cat "$BATS_TEST_DIRNAME/fixtures/panes/permission-prompt.txt")" needs_approval
}

@test "一覧の組み立てが起動する外部コマンドが、変更の前より増えない" {
    local i id
    for i in 1 2 3; do
        id="tower_6666666$i-6666-4666-8666-666666666666"
        save_metadata "$id" "" "$WORK"
        create_mock_jsonl s "${id#tower_}" "$CLAUDE_TOWER_TEST_ROOT" >/dev/null
        session_tmux new-session -d -s "$id" "sleep 600"
    done
    command -v strace >/dev/null || skip "strace is not installed"
    # The least of 4 builds: now and then one also renews a cache that expired.
    count() {
        local n least=9999
        for n in 1 2 3 4; do
            strace -f -qq -e trace=execve -o "$BATS_TEST_TMPDIR/st" "$SCRIPTS/session-list.sh" --json >/dev/null 2>&1
            n=$(grep -c 'execve(.*= 0' "$BATS_TEST_TMPDIR/st")
            ((n >= least)) || least=$n
        done
        echo "$least"
    }
    count >/dev/null
    # On a loaded machine every build of a round can renew a cache, so one round
    # may differ by one. A command per row or per list differs in all of them.
    local before after round
    for round in 1 2 3; do
        rm -rf "$CLAUDE_TOWER_METADATA_DIR/state"
        before=$(count)
        mkdir -p "$CLAUDE_TOWER_METADATA_DIR/state"
        for i in 1 2 3; do echo "needs_reply $(date +%s).000" >"$CLAUDE_TOWER_METADATA_DIR/state/tower_6666666$i-6666-4666-8666-666666666666"; done
        after=$(count)
        echo "before=$before after=$after"
        ((after > before)) || break
    done
    [ "$after" -le "$before" ]
    CLAUDE_TOWER_HOOKS=1 bash -c 'source "$0/tmux-plugin/lib/common.sh"; session_hooks_flag_set' "$PROJECT_ROOT"
    run ! grep -q 'ToolUse' "$CLAUDE_TOWER_METADATA_DIR/session-hooks.json"
}

@test "README に、記録の置き場・項目・設定の変数・フックを渡さない条件がある" {
    local w
    for w in 'events/events-YYYY-MM.jsonl' '`renew`' CLAUDE_TOWER_HOOKS CLAUDE_TOWER_SENDER CLAUDE_TOWER_EVENTS_KEEP_MONTHS '--settings'; do
        grep -qF -- "$w" "$PROJECT_ROOT/README.md" || { echo "missing: $w"; return 1; }
    done
}

@test "登録・完了・付け直し・解除・削除が、1 件ずつ記録される" {
    save_metadata "$ID" "" "$WORK"
    "$SCRIPTS/session-done.sh" --summary one --session "$ID" >/dev/null 2>&1
    "$SCRIPTS/session-done.sh" --summary two --session "$ID" >/dev/null 2>&1
    # Two readers notice the new work at once: one of them takes the mark off.
    clear_session_done "$ID" &
    clear_session_done "$ID" &
    wait
    "$SCRIPTS/session-done.sh" --summary three --session "$ID" >/dev/null 2>&1
    delete_session "$ID" force >/dev/null
    [ "$(field ev)" = "created done done undone done removed" ]
    [ "$(field renew)" = "- false true - false -" ]
    [ "$(field done)" = "- - - - - true" ]
    [ "$(field project | tr ' ' '\n' | sort -u)" = "$(cd "$WORK" && pwd -P)" ]
    [[ "$(field created)" == "- 20"* ]]
    [ "$(grep -c 'Marked done' "$CLAUDE_TOWER_METADATA_DIR/tower.log")" -eq 3 ]
    [ "$(grep -c 'Session deleted' "$CLAUDE_TOWER_METADATA_DIR/tower.log")" -eq 1 ]
}
