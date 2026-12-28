#!/usr/bin/env bats
# A profile switch and what Claude Code does with a conversation started
# under another credential (#264): the account dialog Tower answers once, and
# only for a switch, and Code Mode conversations, which cannot move at all.

load 'test_helper'

A=bbbbbbbb-1111-4111-8111-111111111111
SCRIPTS="$PROJECT_ROOT/tmux-plugin/scripts"

setup() {
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-pac-$$-${BATS_TEST_NUMBER}"
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    W="$BATS_TEST_TMPDIR/work"
    OUT="$BATS_TEST_TMPDIR/out"
    mkdir -p "$W" "$CLAUDE_LIVE_SESSIONS_DIR"
    : >"$OUT"
    export CLAUDE_TOWER_PROGRAM="$PROJECT_ROOT/tests/fixtures/fake-claude-account.sh $CLAUDE_LIVE_SESSIONS_DIR $OUT"
    unset ANTHROPIC_MODEL ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
    export TOWER_MOVE_WATCH_SECS=20
    source_common
    setup_test_env
    export CLAUDE_PROJECTS_DIR
    printf 'tok' >"$BATS_TEST_TMPDIR/key"
    printf 'ANTHROPIC_BASE_URL=https://api.example.com\nANTHROPIC_AUTH_TOKEN=@file:%s\n' "$BATS_TEST_TMPDIR/key" \
        >"$CLAUDE_TOWER_PROFILE_DIR/ds.env"
    printf 'CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0\n' >"$CLAUDE_TOWER_PROFILE_DIR/plain.env"
    create_mock_metadata "tower_$A" >/dev/null
    JSONL=$(create_mock_jsonl "-pac" "$A" "$W")
}

teardown() { teardown_test_env; }

_switch() { env -u TMUX -u TMUX_PANE "$SCRIPTS/profile.sh" switch "$@"; }

# Wait (10 s) for line $1 in the fake's log.
_logged() {
    local i
    for ((i = 0; i < 100; i++)); do
        grep -qx "$1" "$OUT" && return 0
        sleep 0.1
    done
    cat "$OUT"
    session_tmux capture-pane -p -t "tower_$A:^"
    return 1
}

_run_session() {
    env -u TMUX -u TMUX_PANE -u TOWER_START_DETACH "$SCRIPTS/session-restore.sh" "$A" >/dev/null 2>&1
    _logged start
    sleep 0.3
}

@test "account: a switch to another endpoint is carried through both questions" {
    _run_session
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    _logged copied
    [ "$(grep -c '^enter' "$OUT")" -eq 2 ]
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$A.moving" ]
}

@test "account: a slow screen gets one key at a time, never Enter on Exit" {
    _run_session
    session_tmux set-environment -g FAKE_LAG 0.7
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    _logged copied
    grep -qx 'enter choose 1' "$OUT"
    run grep -c '^enter' "$OUT"
    [ "$output" = 2 ]
}

@test "account: answered with another window in front, which gets no key" {
    _run_session
    session_tmux new-window -t "tower_$A" "cat >'$BATS_TEST_TMPDIR/other'"
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    _logged copied
    [ ! -s "$BATS_TEST_TMPDIR/other" ]
}

@test "account: the copy's new id is recorded, however late claude writes it" {
    local new=cccccccc-1111-4111-8111-111111111111 i
    create_mock_jsonl "-pac" "$new" "$W" >/dev/null
    _run_session
    session_tmux set-environment -g FAKE_NEW_ID "$new"
    session_tmux set-environment -g FAKE_ID_LAG 4
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    _logged copied
    for ((i = 0; i < 50; i++)); do
        grep -qx "live_id=$new" "$CLAUDE_TOWER_METADATA_DIR/tower_$A.meta" && break
        sleep 0.1
    done
    grep -qx "live_id=$new" "$CLAUDE_TOWER_METADATA_DIR/tower_$A.meta"
}

@test "account: a switch back to claude too" {
    printf 'ds\n' >"$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile"
    _run_session
    run _switch claude --session "$A"
    [ "$status" -eq 0 ]
    _logged copied
}

@test "account: a dormant switch is carried through at the next start" {
    echo start >"$OUT"
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    env -u TMUX -u TMUX_PANE -u TOWER_START_DETACH "$SCRIPTS/session-restore.sh" "$A" >/dev/null 2>&1
    _logged copied
}

@test "account: without a switch the dialog is left for the person, as needs_approval" {
    echo start >"$OUT"
    env -u TMUX -u TMUX_PANE -u TOWER_START_DETACH "$SCRIPTS/session-restore.sh" "$A" >/dev/null 2>&1
    sleep 4
    run grep -c '^enter' "$OUT"
    [ "$output" = 0 ]
    local text
    text=$(session_tmux capture-pane -p -t "tower_$A:^")
    pane_shows_account_dialog "$text"
    [ "$(classify_pane_wait "$(grep -v '^$' <<<"$text")")" = permission ]
}

@test "account: a dialog naming another kind of credential is not answered" {
    _run_session
    session_tmux set-environment -g FAKE_USING 'someone@example.com'
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
    sleep 5
    run grep -c '^enter' "$OUT"
    [ "$output" = 0 ]
}

@test "account: a conversation quoting the dialog is not taken for it" {
    run pane_shows_account_dialog "● It says: This session belongs to another account
  ❯ Exit Claude Code
    Copy to me and continue
  enter to confirm · esc to exit
● and that is all.
────────
❯ 
────────
  auto mode on"
    [ "$status" -ne 0 ]
}

@test "code mode: such a conversation is refused before anything stops, even with --force" {
    printf '{"type":"repl-mode","replMode":true,"sessionId":"%s"}\n' "$A" >>"$JSONL"
    _run_session
    local before p
    before=$(session_tmux display-message -p -t "tower_$A:^" '#{pane_pid}')
    for p in ds plain; do
        run _switch "$p" --session "$A" --force
        [ "$status" -eq 1 ]
        [[ "$output" == *"Code Mode"* ]]
    done
    [ "$(session_tmux display-message -p -t "tower_$A:^" '#{pane_pid}')" = "$before" ]
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile" ]
}

@test "code mode: a dormant one is refused too; one started without it is not" {
    printf '{"type":"repl-mode","replMode":true,"sessionId":"%s"}\n' "$A" >>"$JSONL"
    run _switch ds --session "$A"
    [ "$status" -eq 1 ]
    printf '{"type":"repl-mode","replMode":false,"sessionId":"%s"}\n' "$A" >>"$JSONL"
    run _switch ds --session "$A"
    [ "$status" -eq 0 ]
}

@test "mark: only a switch between a login and a key leaves one, and going back takes it off" {
    local m="$CLAUDE_TOWER_METADATA_DIR/tower_$A.moving"
    _switch claude --session "$A"
    [ ! -e "$m" ]
    _switch plain --session "$A"
    [ ! -e "$m" ]
    _switch ds --session "$A"
    [ "$(cat "$m")" = "login key" ]
    _switch claude --session "$A"
    [ ! -e "$m" ]
}

@test "credentials: an endpoint with ANTHROPIC_API_KEY is refused, claude would send its login" {
    printf 'ANTHROPIC_BASE_URL=https://api.example.com\nANTHROPIC_API_KEY=@file:%s\n' "$BATS_TEST_TMPDIR/key" \
        >"$CLAUDE_TOWER_PROFILE_DIR/k.env"
    run profile_load k
    [ "$status" -eq 1 ]
}

@test "credentials: a settings file that replaces them stops the start and the switch" {
    mkdir -p "$W/.claude" "$W/sub"
    printf '{"env": {"ANTHROPIC_AUTH_TOKEN": "marker-settings"}}\n' >"$W/.claude/settings.json"
    _run_session
    run _switch ds --session "$A"
    [ "$status" -eq 1 ]
    [[ "$output" == *"ANTHROPIC_AUTH_TOKEN in "* ]]
    [[ "$output" != *marker-settings* ]]
    run bash -c "cd '$W/sub' && '$SCRIPTS/profile-exec.sh' ds true"
    [ "$status" -eq 1 ]
    run bash -c "cd '$W/sub' && '$SCRIPTS/profile-exec.sh' plain true"
    [ "$status" -eq 0 ]
}

@test "profile list: no password from the URL, no file content as a model" {
    printf 'ANTHROPIC_BASE_URL=https://me:marker-pw@api.example.com/v1?k=marker-q\nANTHROPIC_AUTH_TOKEN=@file:%s\n' \
        "$BATS_TEST_TMPDIR/key" >"$CLAUDE_TOWER_PROFILE_DIR/u.env"
    printf 'ANTHROPIC_MODEL=@file:%s\n' "$BATS_TEST_TMPDIR/key" >"$CLAUDE_TOWER_PROFILE_DIR/m.env"
    printf 'ANTHROPIC_CUSTOM_HEADERS=Authorization: marker-h\n' >"$CLAUDE_TOWER_PROFILE_DIR/h.env"
    run "$SCRIPTS/profile.sh" list
    [[ "$output" == *"https://api.example.com/v1"* ]]
    [[ "$output" != *marker-* ]]
    [[ "$output" == *"ANTHROPIC_MODEL cannot come from a file"* ]]
    [[ "$output" == *"write ANTHROPIC_CUSTOM_HEADERS's value in a file"* ]]
}
