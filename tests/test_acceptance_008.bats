#!/usr/bin/env bats
# Acceptance for 008-instant-ask: `tower ask` puts one question to a
# throwaway Claude that may read and edit files but is asked nothing. Tower
# keeps no session of it, only the question and the answer; Claude keeps its
# transcript.
# Test names equal the scenario names in
# value/008-instant-ask/acceptance/008-instant-ask.feature (the MCP scenarios
# are in mcp-server/tests/test_tower_mcp.py).
#
# The real claude is never started: CLAUDE_TOWER_ASK_CLAUDE points at a fake
# that records how it was started and prints a stream-json reply chosen by
# FAKE_MODE. The behaviour against the real claude (edits allowed, other
# calls refused in dontAsk mode, CLAUDE.md read, transcript kept) was checked
# by hand (#208).

load 'test_helper'

ASK="$PROJECT_ROOT/tmux-plugin/scripts/ask.sh"

setup() {
    export CLAUDE_TOWER_ASK_DIR="$BATS_TEST_TMPDIR/ask"
    export CLAUDE_TOWER_ASK_GRACE=1
    REC="$BATS_TEST_TMPDIR/rec"
    PROJ="$BATS_TEST_TMPDIR/proj"
    mkdir -p "$REC" "$PROJ"
    PROJ=$(cd "$PROJ" && pwd -P)
    export REC
    FAKE="$BATS_TEST_TMPDIR/fake-claude"
    cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$REC/args"
pwd -P >"$REC/cwd"
cat >"$REC/stdin"
env >"$REC/env"
printf '%s\n' "$$" >"$REC/pid"
text() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
echo '{"type":"system","subtype":"init","session_id":"0f1e2d3c-aaaa-4bbb-8ccc-123456789abc"}'
case "${FAKE_MODE:-ok}" in
    ok)
        text "読んでいます"
        echo '{"type":"result","is_error":false,"result":"答えは 42 です","permission_denials":[]}'
        ;;
    slow)
        sleep 3
        echo '{"type":"result","is_error":false,"result":"遅い答え","permission_denials":[]}'
        ;;
    hang)
        text "途中までの答え"
        exec sleep 60
        ;;
    denied)
        echo '{"type":"result","is_error":false,"result":"テストは実行できませんでした","permission_denials":[{"tool_name":"Bash","tool_use_id":"x","tool_input":{"command":"make test"}}]}'
        ;;
    fail)
        echo "API Error: overloaded" >&2
        exit 1
        ;;
    child)
        # A long command claude started, and a claude that ignores TERM.
        trap '' TERM
        sleep 47 &
        printf '%s\n' "$!" >"$REC/child"
        text "途中"
        exec sleep 60
        ;;
esac
EOF
    chmod +x "$FAKE"
    export CLAUDE_TOWER_ASK_CLAUDE="$FAKE"
}

teardown() {
    local p
    if [[ -f "$REC/pid" ]]; then
        read -r p <"$REC/pid"
        kill "$p" 2>/dev/null || true
    fi
}

# Wait up to $2 seconds (default 10) for run $1 to end.
wait_run() {
    local i
    for ((i = 0; i < ${2:-10} * 10; i++)); do
        [[ -f "$CLAUDE_TOWER_ASK_DIR/$1/status" ]] && return 0
        sleep 0.1
    done
    return 1
}

@test "質問を渡すと、答えを待たずに問い合わせの id が返る" {
    export FAKE_MODE=slow
    local start end
    start=$(date +%s)
    run "$ASK" start "$PROJ" "何をするリポジトリですか"
    end=$(date +%s)
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]]
    ((end - start < 3))
    id="$output"
    run "$ASK" show "$id"
    [ "${lines[0]}" = running ]
    wait_run "$id"
}

@test "Claude はそのディレクトリで、ファイルの読み取りと編集を許され、承認の要るほかの操作は確認せずに拒否する設定で起動される" {
    id=$("$ASK" start "$PROJ" "設定はどこで決まりますか")
    wait_run "$id"
    [ "$(cat "$REC/cwd")" = "$PROJ" ]
    [ "$(cat "$REC/stdin")" = "設定はどこで決まりますか" ]
    args=$(cat "$REC/args")
    [[ "$args" == *$'--permission-mode\ndontAsk'* ]]
    [[ "$args" == *$'--tools\nBash,Read,Grep,Glob,Edit,Write\n'* ]]
    [[ "$args" == *$'--allowedTools\nRead\nGrep\nGlob\nEdit\nWrite\n'* ]]
    [[ "$args" == *$'-p\n'* ]]
    [[ "$args" == *--strict-mcp-config* ]]
    # An ordinary session otherwise (#208): the transcript is kept, and the
    # settings, CLAUDE.md and hooks of the directory are loaded.
    [[ "$args" != *--no-session-persistence* ]]
    [[ "$args" != *--setting-sources* ]]
    [[ "$args" != *disableAllHooks* ]]
    [[ "$args" != *--bare* ]]
}

@test "Claude が答えると、状態が ok になり、問いと答えと会話記録の session id が記録に残る" {
    id=$("$ASK" start "$PROJ" "答えは?")
    wait_run "$id"
    run "$ASK" show "$id"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = ok ]
    [[ "$output" == *"答えは 42 です"* ]]
    [ "${lines[-1]}" = "Session: 0f1e2d3c-aaaa-4bbb-8ccc-123456789abc" ]
    [ "$(cat "$CLAUDE_TOWER_ASK_DIR/$id/question")" = "答えは?" ]
    [ ! -e "$CLAUDE_TOWER_ASK_DIR/$id/stream.jsonl" ]
    [ ! -e "$CLAUDE_TOWER_ASK_DIR/$id/stderr" ]
    run "$ASK" show "$id" --json
    [ "$(jq -r .state <<<"$output")" = ok ]
    [ "$(jq -r .answer <<<"$output")" = "答えは 42 です" ]
    [ "$(jq -r .question <<<"$output")" = "答えは?" ]
    [ "$(jq -r .session_id <<<"$output")" = "0f1e2d3c-aaaa-4bbb-8ccc-123456789abc" ]
}

@test "時間の上限を超えると、Claude が止められ、そこまでの答えが timeout の状態で読める" {
    export FAKE_MODE=hang
    id=$("$ASK" start "$PROJ" --timeout 2 "長い調査")
    wait_run "$id" 10
    read -r p <"$REC/pid"
    # `! cmd` mid-test never fails a bats test; check the status instead.
    run kill -0 "$p"
    [ "$status" -ne 0 ]
    run "$ASK" show "$id"
    [ "${lines[0]}" = timeout ]
    [[ "$output" == *"途中までの答え"* ]]
}

@test "tower ask: the time limit also stops what claude started, even if claude ignores TERM" {
    export FAKE_MODE=child
    id=$("$ASK" start "$PROJ" --timeout 1 "長い調査")
    wait_run "$id" 10
    read -r c <"$REC/child"
    run kill -0 "$c"
    [ "$status" -ne 0 ]
    run "$ASK" show "$id"
    [ "${lines[0]}" = timeout ]
}

@test "tower ask: directories under the record that are not runs are neither listed nor pruned" {
    export CLAUDE_TOWER_ASK_KEEP=1
    mkdir -p "$CLAUDE_TOWER_ASK_DIR/aaa-not-a-run"
    id=$("$ASK" start "$PROJ" "q")
    wait_run "$id"
    [ -d "$CLAUDE_TOWER_ASK_DIR/aaa-not-a-run" ]
    run "$ASK" list
    [ "${#lines[@]}" -eq 1 ]
    [[ "${lines[0]}" == "$id"* ]]
}

@test "拒否された操作が、答えに添えて返る" {
    export FAKE_MODE=denied
    id=$("$ASK" start "$PROJ" "テストを実行して")
    wait_run "$id"
    run "$ASK" show "$id"
    [ "${lines[0]}" = ok ]
    [[ "$output" == *"Denied:"* ]]
    [[ "$output" == *"- Bash: make test"* ]]
    run "$ASK" show "$id" --json
    [ "$(jq -r '.denied[0]' <<<"$output")" = "Bash: make test" ]
}

@test "Claude が失敗すると、状態が failed になり、理由が返る" {
    export FAKE_MODE=fail
    id=$("$ASK" start "$PROJ" "答えは?")
    wait_run "$id"
    run "$ASK" show "$id"
    [ "${lines[0]}" = failed ]
    [[ "$output" == *"exit code 1"* ]]
    [[ "$output" == *"API Error: overloaded"* ]]
}

@test "実行していたプロセスが状態を書かずに終了した問い合わせは failed になる" {
    local id=20260101-000000-1
    mkdir -p "$CLAUDE_TOWER_ASK_DIR/$id"
    echo "q" >"$CLAUDE_TOWER_ASK_DIR/$id/question"
    echo 1 >"$CLAUDE_TOWER_ASK_DIR/$id/started"
    # A pid that is surely not an ask worker: this shell's own.
    echo "$$" >"$CLAUDE_TOWER_ASK_DIR/$id/pid"
    run "$ASK" show "$id"
    [ "${lines[0]}" = failed ]
}

@test "tower ask list は問い合わせを新しい順に出力し、上限を超えた古い記録を削除する" {
    export CLAUDE_TOWER_ASK_KEEP=2
    local a b c
    a=$("$ASK" start "$PROJ" "一つ目")
    wait_run "$a"
    b=$("$ASK" start "$PROJ" "二つ目")
    wait_run "$b"
    c=$("$ASK" start "$PROJ" "三つ目")
    wait_run "$c"
    run "$ASK" list
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "$c"$'\tok\t'"$PROJ"$'\t三つ目' ]
    [ "${lines[1]}" = "$b"$'\tok\t'"$PROJ"$'\t二つ目' ]
    [ ! -e "$CLAUDE_TOWER_ASK_DIR/$a" ]
    run "$ASK" list --json
    [ "$(jq -r '.[0].question' <<<"$output")" = "三つ目" ]
}

@test "Claude Code のセッションの中から問い合わせても、そのセッションの環境変数は Claude に渡らない" {
    id=$(CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=sdk-cli TMUX=/tmp/x,1,0 TMUX_PANE=%3 \
        "$ASK" start "$PROJ" "答えは?")
    wait_run "$id"
    run grep -E '^(CLAUDECODE|CLAUDE_CODE_ENTRYPOINT|TMUX|TMUX_PANE)=' "$REC/env"
    [ "$status" -ne 0 ]
    grep -q '^CLAUDE_TOWER_ASK_DIR=' "$REC/env"
    id=$(TOWER_START_DETACH=1 "$ASK" start "$PROJ" "答えは?")
    wait_run "$id"
    run grep '^TOWER_' "$REC/env"
    [ "$status" -ne 0 ]
}

@test "存在しないディレクトリ・空の質問・範囲外の上限では、問い合わせを作らずに終了コード 2 で終わる" {
    run "$ASK" start "$BATS_TEST_TMPDIR/nope" "q"
    [ "$status" -eq 2 ]
    run "$ASK" start "$PROJ" "   "
    [ "$status" -eq 2 ]
    run "$ASK" start "$PROJ" --timeout 0 "q"
    [ "$status" -eq 2 ]
    run "$ASK" start "$PROJ" --timeout 901 "q"
    [ "$status" -eq 2 ]
    [ ! -d "$CLAUDE_TOWER_ASK_DIR" ] || [ -z "$(ls -A "$CLAUDE_TOWER_ASK_DIR")" ]
    id=$("$ASK" start "$PROJ" "q")
    [ "$(cat "$CLAUDE_TOWER_ASK_DIR/$id/timeout")" = 300 ]
    wait_run "$id"
}

@test "tower ask: the question can come from stdin, and a run id is never taken as a path" {
    id=$(printf '複数行の\n質問' | "$ASK" start "$PROJ" --question-file -)
    wait_run "$id"
    [ "$(cat "$REC/stdin")" = $'複数行の\n質問' ]
    run "$ASK" show "../../etc"
    [ "$status" -eq 1 ]
    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" ask show "$id"
    [ "${lines[0]}" = ok ]
}
