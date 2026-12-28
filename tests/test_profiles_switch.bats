#!/usr/bin/env bats
# `tower profile switch` on running sessions, and what a damaged or unusable
# profile does to a start (value/012-provider-profiles, REQ-012-003, 006,
# 012, 015 to 018). A fake claude registers itself as the real one does, so
# the switch finds its pid and waits for it to end.

load 'test_helper'

A=aaaaaaaa-1111-4111-8111-111111111111

setup() {
    export CLAUDE_TOWER_SESSION_SOCKET="tower-test-psw-$$-${BATS_TEST_NUMBER}"
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    W="$BATS_TEST_TMPDIR/work"
    mkdir -p "$W" "$BATS_TEST_TMPDIR/bin" "$CLAUDE_LIVE_SESSIONS_DIR"
    : >"$BATS_TEST_TMPDIR/starts"
    cat >"$BATS_TEST_TMPDIR/bin/claude" <<EOF
#!/usr/bin/env bash
id=""
prev=""
for a in "\$@"; do
    [[ "\$prev" == --resume || "\$prev" == --session-id ]] && id="\$a"
    prev="\$a"
done
printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive"}' "\$\$" "\$id" "\$PWD" >"$CLAUDE_LIVE_SESSIONS_DIR/\$\$.json"
printf 'args=%s model=%s\n' "\$*" "\${ANTHROPIC_MODEL:-none}" >>"$BATS_TEST_TMPDIR/starts"
clear
[[ -f "$BATS_TEST_TMPDIR/screen" ]] && cat "$BATS_TEST_TMPDIR/screen"
exec sleep 300
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/claude"
    export CLAUDE_TOWER_PROGRAM="$BATS_TEST_TMPDIR/bin/claude"
    unset ANTHROPIC_MODEL ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
    source_common
    setup_test_env
    export CLAUDE_PROJECTS_DIR
    printf 'ANTHROPIC_MODEL=other-model\n' >"$CLAUDE_TOWER_PROFILE_DIR/other.env"
    create_mock_metadata "tower_$A" >/dev/null
    create_mock_jsonl "-psw" "$A" "$W" >/dev/null
}

teardown() {
    teardown_test_env
}

SCRIPTS="$PROJECT_ROOT/tmux-plugin/scripts"

_switch() { env -u TMUX -u TMUX_PANE "$SCRIPTS/profile.sh" switch "$@"; }

# Wait until the fake claude has been started $1 times.
_starts() {
    local i n
    for ((i = 0; i < 100; i++)); do
        n=$(wc -l <"$BATS_TEST_TMPDIR/starts")
        ((n >= $1)) && return 0
        sleep 0.1
    done
    cat "$BATS_TEST_TMPDIR/starts"
    session_tmux capture-pane -p -t "tower_$A:^"
    return 1
}

_run_session() {
    env -u TMUX -u TMUX_PANE "$SCRIPTS/session-restore.sh" "$A" >/dev/null 2>&1
    _starts 1
    sleep 0.3
}

_pane_pid() { session_tmux display-message -p -t "tower_$A:^" '#{pane_pid}'; }

@test "switch: a running session resumes the same conversation with the profile" {
    _run_session
    run _switch other --session "$A"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Moved to other"* ]]
    _starts 2
    run tail -n 1 "$BATS_TEST_TMPDIR/starts"
    [[ "$output" == *"--resume $A"* ]]
    [[ "$output" == *"model=other-model"* ]]
    profile_of_set "tower_$A"
    [ "$PROFILE_OF" = other ]
}

@test "switch: back to claude, the profile's variables are gone" {
    printf 'other\n' >"$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile"
    _run_session
    run _switch claude --session "$A"
    [ "$status" -eq 0 ]
    _starts 2
    run cat "$BATS_TEST_TMPDIR/starts"
    [[ "${lines[0]}" == *"model=other-model"* ]]
    [[ "${lines[1]}" == *"model=none"* ]]
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile" ]
}

@test "switch: types into the session's own window when another is in front" {
    _run_session
    session_tmux new-window -t "tower_$A" "exec cat"
    run _switch other --session "$A"
    [ "$status" -eq 0 ]
    _starts 2
    run session_tmux capture-pane -p -t "tower_$A"
    [[ "$output" != *profile-exec.sh* ]]
}

@test "switch: refuses while a permission prompt is on screen, in colour too" {
    printf 'Do you want to proceed?\n\033[34m❯\033[39m \033[2m1.\033[22m Yes\n  2. No\n\nEsc to cancel\n' >"$BATS_TEST_TMPDIR/screen"
    _run_session
    local before
    before=$(_pane_pid)
    run _switch other --session "$A"
    [ "$status" -eq 1 ]
    [[ "$output" == *"asking you something"* ]]
    [ "$(_pane_pid)" = "$before" ]
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile" ]
}

@test "switch: an unusable profile leaves the session running" {
    printf 'ANTHROPIC_BASE_URL=https://api.example.com\n' >"$CLAUDE_TOWER_PROFILE_DIR/bad.env"
    _run_session
    local before
    before=$(_pane_pid)
    run _switch bad --session "$A" --force
    [ "$status" -eq 1 ]
    [ "$(_pane_pid)" = "$before" ]
}

@test "switch: refuses a session whose launch is still being typed" {
    session_tmux new-session -d -s "tower_$A" -c "$W" "exec cat"
    run _switch other --session "$A"
    [ "$status" -eq 1 ]
    [[ "$output" == *"still starting"* ]]
}

@test "switch: a dormant session only records the profile, and restore uses it over the default" {
    printf 'ANTHROPIC_MODEL=default-model\n' >"$CLAUDE_TOWER_PROFILE_DIR/dflt.env"
    printf 'dflt\n' >"$CLAUDE_TOWER_PROFILE_DIR/default"
    run _switch other --session "$A"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Will start with other"* ]]
    run session_tmux has-session -t "tower_$A"
    [ "$status" -ne 0 ]
    _run_session
    run cat "$BATS_TEST_TMPDIR/starts"
    [[ "$output" == *"model=other-model"* ]]
}

@test "restore: a damaged record is refused and kept, not resumed with claude" {
    : >"$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile"
    run env -u TMUX -u TMUX_PANE "$SCRIPTS/session-restore.sh" "$A"
    [ "$status" -ne 0 ]
    [[ "$output" == *"empty or damaged"* ]]
    [ -e "$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile" ]
    run session_tmux has-session -t "tower_$A"
    [ "$status" -ne 0 ]
}

@test "records: a name without a newline is read; a damaged default is not claude" {
    printf 'other' >"$CLAUDE_TOWER_METADATA_DIR/tower_$A.profile"
    profile_of_set "tower_$A"
    [ "$PROFILE_OF" = other ]
    printf 'Not A Name\n' >"$CLAUDE_TOWER_PROFILE_DIR/default"
    profile_default_set
    [ "$PROFILE_DEFAULT" != claude ]
    run profile_load "$PROFILE_DEFAULT"
    [ "$status" -eq 1 ]
}

@test "start: an unusable profile makes no session, no project directory, and says how to use Claude" {
    printf 'gone\n' >"$CLAUDE_TOWER_PROFILE_DIR/default"
    run "$SCRIPTS/session-open.sh" "$W" --no-group
    [ "$status" -ne 0 ]
    [[ "$output" == *"--profile claude"* ]]
    run "$SCRIPTS/project-new.sh" fresh --parent "$BATS_TEST_TMPDIR" --no-group
    [ "$status" -ne 0 ]
    [ ! -e "$BATS_TEST_TMPDIR/fresh" ]
    run session_tmux list-sessions
    [ "$status" -ne 0 ]
}

@test "profile_load: a key pasted alone never appears in the reason" {
    printf 'sk-pasted-marker==\n' >"$CLAUDE_TOWER_PROFILE_DIR/paste.env"
    profile_load paste || true
    [ -n "$PROFILE_ERR" ]
    [[ "$PROFILE_ERR" != *sk-pasted-marker* ]]
}

@test "profile-exec: Claude's own credentials and the last profile's variables are dropped" {
    printf 'tok' >"$BATS_TEST_TMPDIR/key"
    printf 'ANTHROPIC_BASE_URL=https://api.example.com\nANTHROPIC_AUTH_TOKEN=@file:%s\n' "$BATS_TEST_TMPDIR/key" \
        >"$CLAUDE_TOWER_PROFILE_DIR/ds.env"
    run env ANTHROPIC_API_KEY=mine CLAUDE_CODE_OAUTH_TOKEN=mine OLD_VAR=old \
        CLAUDE_TOWER_PROFILE=x CLAUDE_TOWER_PROFILE_VARS=OLD_VAR \
        "$SCRIPTS/profile-exec.sh" ds bash -c \
        'echo "${ANTHROPIC_API_KEY-unset} ${CLAUDE_CODE_OAUTH_TOKEN-unset} ${OLD_VAR-unset} $ANTHROPIC_AUTH_TOKEN"'
    [ "$status" -eq 0 ]
    [ "$output" = "unset unset unset tok" ]
}

@test "servers: a profile session's values stay out, the user's own value stays in" {
    ANTHROPIC_MODEL=users-own session_tmux new-session -d -s keep "exec cat"
    CLAUDE_TOWER_PROFILE=other CLAUDE_TOWER_PROFILE_VARS=ANTHROPIC_MODEL ANTHROPIC_MODEL=leak-marker \
        _scrub_session_server_env
    run session_tmux show-environment -g ANTHROPIC_MODEL
    [ "$output" = "ANTHROPIC_MODEL=users-own" ]

    CLAUDE_TOWER_PROFILE=other CLAUDE_TOWER_PROFILE_VARS=ANTHROPIC_MODEL ANTHROPIC_MODEL=leak-marker \
        nav_tmux new-session -d -s navprobe "exec cat"
    # Counted, not `run`: a failure would print the runner's environment.
    [ "$(nav_tmux show-environment -g | grep -c '^PATH=')" = 1 ]
    [ "$(nav_tmux show-environment -g | grep -c leak-marker)" = 0 ]
    [ "$(nav_tmux show-environment -g | grep -c '^CLAUDE_TOWER_PROFILE=')" = 0 ]
}
