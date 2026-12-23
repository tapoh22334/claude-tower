#!/usr/bin/env bats
# The record of what happened to each session (#242): lib/events.sh, the hook
# receiver scripts/session-hook.sh, and the places in Tower that add to it.

bats_require_minimum_version 1.5.0
load 'test_helper'

UUID="55555555-5555-4555-8555-555555555555"
ID="tower_$UUID"
HOOK="$PROJECT_ROOT/tmux-plugin/scripts/session-hook.sh"

setup() {
    source_common
    setup_test_env
    export CLAUDE_LIVE_SESSIONS_DIR="${BATS_TEST_TMPDIR}/live-sessions"
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR" "$BATS_TEST_TMPDIR/work"
    unset CLAUDECODE CLAUDE_TOWER_SENDER CLAUDE_TOWER_SESSION_ID
}

teardown() {
    teardown_test_env
}

# hook ARG [JSON]: the receiver as Claude Code runs it.
hook() {
    [ -n "${HOOK_REMOVED:-}" ] || : >>"$CLAUDE_TOWER_METADATA_DIR/${HOOK_ID-$ID}.meta"
    printf '%s' "${2:-}" | CLAUDE_TOWER_SESSION_ID="${HOOK_ID-$ID}" "$HOOK" "$1"
}
log() { cat "$CLAUDE_TOWER_METADATA_DIR"/events/events-*.jsonl 2>/dev/null; }
state_of() { local s=""; read -r s _ <"$CLAUDE_TOWER_METADATA_DIR/state/${1:-$ID}"; echo "$s"; }
prompt_json() { printf '{"session_id":"%s","hook_event_name":"UserPromptSubmit","prompt":"%s"}' "$UUID" "$1"; }

@test "hook: a start, a prompt and the end of a turn are recorded in order" {
    hook started "{\"session_id\":\"$UUID\",\"source\":\"startup\"}"
    [ "$(state_of)" = needs_reply ]
    hook prompt "$(prompt_json 'secret words')"
    [ "$(state_of)" = working ]
    hook turn-end '{"last_assistant_message":"x","background_tasks":[],"session_crons":[]}'
    [ "$(state_of)" = needs_reply ]
    run log
    [ "${#lines[@]}" -eq 3 ]
    [[ "${lines[0]}" == *'"ev":"run","src":"hook","why":"start","cid":"'"$UUID"'","state":"needs_reply"}' ]]
    [[ "${lines[1]}" == '{"v":1,"ts":'[0-9]*',"id":"'"$ID"'","ev":"input","src":"hook","from":"owner","state":"working"}' ]]
    [[ "${lines[2]}" == *'"ev":"state","src":"hook","state":"needs_reply"}' ]]
    [[ "$output" != *secret* ]]
}

@test "hook: a turn that ends with a background task is background; without the key it is needs_reply" {
    hook turn-end '{"background_tasks":[{"id":"a","type":"shell"}],"session_crons":[]}'
    [ "$(state_of)" = background ]
    hook turn-end '{"last_assistant_message":"old version"}'
    [ "$(state_of)" = needs_reply ]
}

# Claude Code hands the JSON over a socket, and /dev/stdin cannot be opened
# when it is one: read that way, every payload was empty.
@test "hook: the input can come over a socket" {
    command -v python3 >/dev/null || skip "python3 is not installed"
    : >"$CLAUDE_TOWER_METADATA_DIR/$ID.meta"
    CLAUDE_TOWER_SESSION_ID="$ID" python3 - "$HOOK" <<'PY'
import socket, subprocess, sys
ours, theirs = socket.socketpair()
p = subprocess.Popen([sys.argv[1], "turn-end"], stdin=theirs)
theirs.close()
ours.sendall(b'{"background_tasks":[{"id":"a"}]}\n')
ours.close()
p.wait()
PY
    [ "$(state_of)" = background ]
}

@test "hook: text that quotes the key does not decide the state" {
    hook turn-end '{"last_assistant_message":"it said \"background_tasks\":[] there","background_tasks":[{"id":"a"}]}'
    [ "$(state_of)" = background ]
}

@test "hook: an interrupt is needs_reply, a permission request needs_approval" {
    hook prompt "$(prompt_json go)"
    hook asks '{"tool_name":"Bash","agent_id":"a1"}'
    [ "$(state_of)" = needs_approval ]
    hook interrupted '{"reason":"stop"}'
    [ "$(state_of)" = needs_reply ]
    [ "$(log | grep -c '"ev":"state"')" -eq 2 ]
}

@test "hook: compaction and a subagent's prompt change nothing" {
    hook prompt "$(prompt_json go)"
    hook started '{"source":"compact"}'
    hook prompt '{"agent_id":"a1","prompt":"x"}'
    [ "$(state_of)" = working ]
    [ "$(log | wc -l)" -eq 1 ]
}

@test "hook: the end of Claude empties the state; /clear does not" {
    hook prompt "$(prompt_json go)"
    hook ended '{"reason":"clear"}'
    [ "$(state_of)" = working ]
    hook ended '{"reason":"prompt_input_exit"}'
    [ ! -s "$CLAUDE_TOWER_METADATA_DIR/state/$ID" ]
    [ "$(log | grep -c '"ev":"end"')" -eq 1 ]
}

@test "hook: one that arrives after the session was removed leaves nothing behind" {
    local what
    for what in started prompt turn-end asks interrupted ended; do HOOK_REMOVED=1 hook "$what" '{}'; done
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/state/$ID" ]
    [ -z "$(log)" ]
}

@test "hook: a reader never finds the state empty while it is being rewritten" {
    hook_state_write "$ID" working 1000.000
    (for i in {1001..3000}; do hook_state_write "$ID" needs_approval "$i.000"; hook_state_write "$ID" working "$i.500"; done) &
    local n=0 bad=0
    while kill -0 $! 2>/dev/null; do hook_state_read "$ID" || ((++bad)); ((++n)); done
    [ "$n" -gt 100 ]
    [ "$bad" -eq 0 ]
}

@test "hook: a turn that ends unchanged moves the time on and writes no line" {
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/state"
    echo "needs_reply 1000.000" >"$CLAUDE_TOWER_METADATA_DIR/state/$ID"
    hook turn-end '{"background_tasks":[]}'
    [ -z "$(log)" ]
    read -r _ ts <"$CLAUDE_TOWER_METADATA_DIR/state/$ID"
    ((${ts%.*} > 1000))
}

@test "hook: a slower hook does not overwrite a newer state" {
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/state"
    echo "working 9999999999.000" >"$CLAUDE_TOWER_METADATA_DIR/state/$ID"
    hook turn-end '{"background_tasks":[]}'
    [ "$(state_of)" = working ]
}

@test "hook: input that begins with a harness mark is auto, and leaves the sender mark alone" {
    session_sender_mark "$ID" 120
    hook prompt "$(prompt_json '<task-notification>\n<task-id>b')"
    hook prompt "$(prompt_json '<agent-message from=\"a\">')"
    hook prompt "$(prompt_json '<system-reminder>')"
    [ "$(log | grep -c '"from":"auto"')" -eq 3 ]
    [ -s "$CLAUDE_TOWER_METADATA_DIR/senders/$ID" ]
}

@test "sender: a mark names one prompt only, and carries the peer" {
    CLAUDE_TOWER_SESSION_ID=tower_peer session_sender_mark "$ID" 120
    hook prompt "$(prompt_json one)"
    hook prompt "$(prompt_json two)"
    run log
    [[ "${lines[0]}" == *'"from":"session","peer":"tower_peer"'* ]]
    [[ "${lines[1]}" == *'"from":"owner"'* ]]
    [[ "${lines[1]}" != *peer* ]]
}

@test "sender: CLAUDE_TOWER_SENDER wins over the surroundings; an expired mark is owner" {
    CLAUDECODE=1 CLAUDE_TOWER_SENDER=owner session_sender_mark "$ID" 120
    hook prompt "$(prompt_json one)"
    CLAUDECODE=1 session_sender_mark "$ID" 120
    hook prompt "$(prompt_json two)"
    CLAUDECODE=1 session_sender_mark "$ID" -5
    hook prompt "$(prompt_json three)"
    session_sender_mark "$ID" 120
    hook prompt "$(prompt_json four)"
    [ "$(log | sed 's/.*"from":"\([a-z]*\)".*/\1/' | tr '\n' ' ')" = "owner session owner owner " ]
}

@test "sender: a value outside the vocabulary is ignored" {
    CLAUDE_TOWER_SENDER='x","y":"' session_sender_mark "$ID" 120
    hook prompt "$(prompt_json one)"
    [[ "$(log)" == *'"from":"owner"'* ]]
}

@test "events: a line over 512 bytes loses its project, not the event" {
    local long
    long="/$(printf 'あ%.0s' {1..250})"
    event_log "$ID" removed tower "" "$long"
    run log
    [ "${#lines[@]}" -eq 1 ]
    [[ "$output" == *'"ev":"removed"'* ]]
    [[ "$output" != *project* ]]
    [ "$(log | wc -c)" -le 512 ]
}

@test "events: a project path with quotes and control characters stays valid JSON" {
    command -v python3 >/dev/null || skip "python3 is not installed"
    event_log "$ID" created tower "" $'/a "b"\\c\td'
    log | python3 -c 'import json,sys; assert json.loads(sys.stdin.read())["project"] == "/a \"b\"\\c\td"'
}

@test "events: only a new month's file prunes, and the number of months can be set" {
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/events"
    : >"$CLAUDE_TOWER_METADATA_DIR/events/events-2001-01.jsonl"
    : >"$CLAUDE_TOWER_METADATA_DIR/events/events-$(date +%Y-%m).jsonl"
    event_log "$ID" end hook
    [ -e "$CLAUDE_TOWER_METADATA_DIR/events/events-2001-01.jsonl" ]
    rm "$CLAUDE_TOWER_METADATA_DIR/events/events-$(date +%Y-%m).jsonl"
    event_log "$ID" end hook
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/events/events-2001-01.jsonl" ]
}

@test "events: a number of months written 08 is eight, and keeps last month" {
    local last
    last=$(date -d "$(date +%Y-%m-01) -1 month" +%Y-%m)
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/events"
    : >"$CLAUDE_TOWER_METADATA_DIR/events/events-$last.jsonl"
    CLAUDE_TOWER_EVENTS_KEEP_MONTHS=08 event_log "$ID" end hook
    [ -e "$CLAUDE_TOWER_METADATA_DIR/events/events-$last.jsonl" ]
}

@test "attention: a screen at work beats a hook that said the turn ended" {
    hook turn-end '{"background_tasks":[]}'
    session_attention "$ID" active "✻ Compacting conversation… (12s · ↑ 1.2k tokens)"
    [ "$ATTENTION" = working ]
    [ "$ATTENTION_HOOKED" = true ]
}

@test "events: a locale whose decimal separator is a comma still writes a number" {
    EPOCHREALTIME_TEST="1797993617,258123" _events_now_set
    [ "$EVENTS_NOW" = 1797993617.258 ]
}

@test "hooks: the settings file names each hook's receiver and this Tower's own registry" {
    command -v python3 >/dev/null || skip "python3 is not installed"
    CLAUDE_TOWER_PROGRAM=claude
    _run_flag() { env CLAUDE_TOWER_PROGRAM="$1" bash -c 'source "$0/tmux-plugin/lib/common.sh"; session_hooks_flag_set; printf "%s" "$HOOKS_FLAG"' "$PROJECT_ROOT"; }
    run _run_flag claude
    [ "$output" = " --settings $CLAUDE_TOWER_METADATA_DIR/session-hooks.json" ]
    run python3 - "$CLAUDE_TOWER_METADATA_DIR/session-hooks.json" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
for name, groups in h.items():
    print(name, groups[0]["hooks"][0]["command"])
PY
    [ "${#lines[@]}" -eq 7 ]
    [[ "$output" == *"StopFailure "*" turn-end"* ]]
    [ "${lines[0]}" = "SessionStart CLAUDE_TOWER_METADATA_DIR='$CLAUDE_TOWER_METADATA_DIR' '$HOOK' started" ]
    [[ "$output" != *ToolUse* ]]
}

@test "hooks: an unchanged settings file is not rewritten" {
    _flag() { CLAUDE_TOWER_HOOKS=1 bash -c 'source "$0/tmux-plugin/lib/common.sh"; session_hooks_flag_set; printf "%s" "$HOOKS_FLAG"' "$PROJECT_ROOT"; }
    _flag >/dev/null
    touch -d '2001-01-01' "$CLAUDE_TOWER_METADATA_DIR/session-hooks.json"
    [ -n "$(_flag)" ]
    [ "$(stat -c %Y "$CLAUDE_TOWER_METADATA_DIR/session-hooks.json")" -lt 1000000000 ]
}

@test "hooks: a registry path the settings could not quote gets no hooks" {
    local odd="$BATS_TEST_TMPDIR/it's"
    mkdir -p "$odd"
    run env CLAUDE_TOWER_METADATA_DIR="$odd" CLAUDE_TOWER_HOOKS=1 bash -c 'source "$0/tmux-plugin/lib/common.sh"; session_hooks_flag_set; printf "[%s]" "$HOOKS_FLAG"' "$PROJECT_ROOT"
    [ "$output" = "[]" ]
}

@test "start: the session's own variables reach its pane only, never the server" {
    TOWER_START_DETACH="" start_claude_session "$ID" "$BATS_TEST_TMPDIR/work" new >/dev/null
    [ "$(session_tmux show-environment -t "=$ID" CLAUDE_TOWER_SESSION_ID)" = "CLAUDE_TOWER_SESSION_ID=$ID" ]
    session_tmux set-environment -g CLAUDE_TOWER_SESSION_ID tower_other
    session_tmux set-environment -g CLAUDE_TOWER_SENDER owner
    _scrub_session_server_env
    run session_tmux show-environment -g
    [[ "$output" != *CLAUDE_TOWER_SESSION_ID* ]]
    [[ "$output" != *CLAUDE_TOWER_SENDER* ]]
}

@test "start: the state of the run before is dropped, and a first prompt is marked" {
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR/state"
    echo "working 1.000" >"$CLAUDE_TOWER_METADATA_DIR/state/$ID"
    echo hello >"$BATS_TEST_TMPDIR/p"
    CLAUDECODE=1 start_claude_session "$ID" "$BATS_TEST_TMPDIR/work" new "$BATS_TEST_TMPDIR/p" >/dev/null
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/state/$ID" ]
    [[ "$(cat "$CLAUDE_TOWER_METADATA_DIR/senders/$ID")" == *" session"* ]]
}

@test "registry: removing a session takes its state and its mark with it" {
    create_mock_metadata "$ID"
    hook prompt "$(prompt_json go)"
    session_sender_mark "$ID" 120
    delete_metadata "$ID"
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/state/$ID" ]
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/senders/$ID" ]
    [[ "$(log)" != *undone* ]]
}

@test "registry: naming a registered session again is not a second start" {
    save_metadata "$ID" "" "$BATS_TEST_TMPDIR/work"
    save_metadata "$ID" "again" "$BATS_TEST_TMPDIR/work"
    [ "$(log | grep -c '"ev":"created"')" -eq 1 ]
    [[ "$(log)" == *"\"project\":\"$BATS_TEST_TMPDIR/work\""* ]]
}

@test "list: --id reports hooks and the project too" {
    create_mock_metadata "$ID"
    hook turn-end '{"background_tasks":[]}'
    session_tmux new-session -d -s "$ID" "sleep 30"
    run "$PROJECT_ROOT/tmux-plugin/scripts/session-list.sh" --json --id "$ID"
    [[ "$output" == *'"hooks":true'* ]]
    [[ "$output" == *'"project":'* ]]
}
