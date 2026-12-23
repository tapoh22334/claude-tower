#!/usr/bin/env bats
# The pane Tower creates inherits the PATH of whoever ran new-session. From an
# ssh login shell without ~/.local/bin, `claude` typed into that pane is
# "command not found" — only when opened through Tower (#50). Tower must not
# leave the lookup to the pane's shell.

load 'test_helper'

setup() {
    setup_test_env
    # These are about finding the program; test_session_events.bats has the
    # --settings that goes after it.
    export CLAUDE_TOWER_HOOKS=0
    export FAKE_HOME="$BATS_TEST_TMPDIR/home"
    mkdir -p "$FAKE_HOME/.local/bin" "$BATS_TEST_TMPDIR/work"
    printf '#!/usr/bin/env bash\n' >"$FAKE_HOME/.local/bin/claude"
    chmod +x "$FAKE_HOME/.local/bin/claude"
}

teardown() {
    teardown_test_env
}

# Run start_claude_session with tmux stubbed; print every session_tmux call.
_run_start() {
    local path="$1" home="$2"
    run env PATH="$path" HOME="$home" CLAUDE_TOWER_PROGRAM=claude bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        session_tmux() { case "$1" in has-session) return 1 ;; *) echo "tmux $*" ;; esac; }
        _wait_for_shell_ready() { :; }
        handle_error() { echo "ERROR: $*"; }
        handle_success() { :; }
        start_claude_session tower_11111111-1111-4111-8111-111111111111 "'"$BATS_TEST_TMPDIR"'/work" new
        echo "rc=$?"
    '
}

@test "start: with claude absent from PATH, the pane is told the absolute ~/.local/bin path" {
    _run_start "/usr/bin:/bin" "$FAKE_HOME"
    [[ "$output" == *"send-keys -t tower_11111111-1111-4111-8111-111111111111 $FAKE_HOME/.local/bin/claude --session-id"* ]]
    [[ "$output" == *"rc=0"* ]]
}

@test "start: with claude on PATH, the resolved absolute path is used" {
    local onpath="$BATS_TEST_TMPDIR/onpath"
    mkdir -p "$onpath"; printf '#!/usr/bin/env bash\n' >"$onpath/claude"; chmod +x "$onpath/claude"
    _run_start "$onpath:/usr/bin:/bin" "$BATS_TEST_TMPDIR/nohome"
    [[ "$output" == *"send-keys -t tower_11111111-1111-4111-8111-111111111111 $onpath/claude --session-id"* ]]
}

@test "start: when claude is nowhere, fail before creating the session" {
    _run_start "/usr/bin:/bin" "$BATS_TEST_TMPDIR/nohome"
    [[ "$output" == *"ERROR:"* ]]
    [[ "$output" != *"new-session"* ]]
    [[ "$output" == *"rc=1"* ]]
}

@test "start: the pane's PATH gets ~/.local/bin so a hand-typed claude works too" {
    _run_start "/usr/bin:/bin" "$FAKE_HOME"
    [[ "$output" == *"new-session"*"-e PATH=$FAKE_HOME/.local/bin:/usr/bin:/bin"* ]]
}

@test "start: an already-absolute CLAUDE_TOWER_PROGRAM is passed through unchanged" {
    run env PATH="/usr/bin:/bin" HOME="$FAKE_HOME" CLAUDE_TOWER_PROGRAM="/opt/x/claude --verbose" bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        session_tmux() { case "$1" in has-session) return 1 ;; *) echo "tmux $*" ;; esac; }
        _wait_for_shell_ready() { :; }
        handle_error() { echo "ERROR: $*"; }
        handle_success() { :; }
        start_claude_session tower_11111111-1111-4111-8111-111111111111 "'"$BATS_TEST_TMPDIR"'/work" resume
    '
    [[ "$output" == *"send-keys -t tower_11111111-1111-4111-8111-111111111111 /opt/x/claude --verbose --resume"* ]]
}

@test "start: a resolved path with a space in it is quoted for the pane's shell" {
    local sp="$BATS_TEST_TMPDIR/sp ace"
    mkdir -p "$sp"; printf '#!/usr/bin/env bash\n' >"$sp/claude"; chmod +x "$sp/claude"
    _run_start "$sp:/usr/bin:/bin" "$BATS_TEST_TMPDIR/nohome"
    [[ "$output" == *"send-keys -t tower_11111111-1111-4111-8111-111111111111 $BATS_TEST_TMPDIR/sp\\ ace/claude --session-id"* ]]
}

@test "start: restart_session resolves the program the same way" {
    run env PATH="/usr/bin:/bin" HOME="$FAKE_HOME" CLAUDE_TOWER_PROGRAM=claude bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        session_tmux() { case "$1" in has-session) return 0 ;; *) echo "tmux $*" ;; esac; }
        _wait_for_shell_ready() { :; }
        handle_error() { echo "ERROR: $*"; }
        handle_success() { :; }
        handle_info() { :; }
        restart_session tower_11111111-1111-4111-8111-111111111111
    '
    [[ "$output" == *"$FAKE_HOME/.local/bin/claude --resume"* ]]
}

# A login shell can take seconds to show its prompt. With TOWER_START_DETACH
# (Navigator's r), the start returns once the tmux session exists and types
# the command from the background, so the key loop is not held (#138).
_run_slow_shell_start() {
    local detach="$1" log="$BATS_TEST_TMPDIR/tmux.log"
    : >"$log"
    run env PATH="$FAKE_HOME/.local/bin:/usr/bin:/bin" HOME="$FAKE_HOME" CLAUDE_TOWER_PROGRAM=claude \
        TOWER_START_DETACH="$detach" LOG="$log" bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/common.sh"
        set +e
        session_tmux() { case "$1" in has-session) return 1 ;; *) echo "tmux $*" >>"$LOG" ;; esac; }
        _wait_for_shell_ready() { sleep 1; }
        handle_error() { echo "ERROR: $*"; }
        handle_success() { :; }
        s=$(date +%s%N)
        start_claude_session tower_11111111-1111-4111-8111-111111111111 "'"$BATS_TEST_TMPDIR"'/work" new
        rc=$?
        echo "rc=$rc ms=$((($(date +%s%N) - s) / 1000000))"
    '
}

@test "start: detached, returns before the shell is ready and types the command later" {
    _run_slow_shell_start 1
    [[ "$output" == *"rc=0 "* ]]
    # The stubbed shell takes a second per wait; returning well under that
    # means the start did not wait for it.
    [ "${output##*ms=}" -lt 500 ]
    grep -q "new-session" "$BATS_TEST_TMPDIR/tmux.log"
    ! grep -q -- "--session-id" "$BATS_TEST_TMPDIR/tmux.log"
    local n
    for ((n = 0; n < 50; n++)); do
        grep -q -- "send-keys .*--session-id" "$BATS_TEST_TMPDIR/tmux.log" && break
        sleep 0.1
    done
    grep -q -- "send-keys .*--session-id" "$BATS_TEST_TMPDIR/tmux.log"
}

@test "start: not detached, the command is typed before the start returns" {
    _run_slow_shell_start ""
    [[ "$output" == *"rc=0"* ]]
    grep -q -- "send-keys .*--session-id" "$BATS_TEST_TMPDIR/tmux.log"
}

@test "start: detached, the line is cleared before the command is typed" {
    _run_slow_shell_start 1
    local n
    for ((n = 0; n < 50; n++)); do
        grep -q -- "--session-id" "$BATS_TEST_TMPDIR/tmux.log" && break
        sleep 0.1
    done
    # C-u comes right before the command: text the user typed into the pane
    # meanwhile must not be run with the command appended to it.
    grep -A1 -- "send-keys .* C-u$" "$BATS_TEST_TMPDIR/tmux.log" | grep -q -- "--session-id"
}

@test "r: _start_one_session returns without waiting for the pane's shell" {
    local stub="$BATS_TEST_TMPDIR/scripts"
    mkdir -p "$stub"
    # A restore that leaves a background child holding nothing open, the way
    # start_claude_session does when TOWER_START_DETACH is set.
    cat >"$stub/session-restore.sh" <<'STUB'
#!/usr/bin/env bash
[[ -n "${TOWER_START_DETACH:-}" ]] || sleep 2
( sleep 2 ) </dev/null >/dev/null 2>&1 &
exit 0
STUB
    chmod +x "$stub/session-restore.sh"
    run bash -c '
        source "'"$PROJECT_ROOT"'/tmux-plugin/lib/nav/nav-start.sh"
        SCRIPT_DIR="'"$stub"'"
        _mark_session_starting() { :; }
        s=$(date +%s%N)
        _start_one_session tower_x
        echo "rc=$? ms=$((($(date +%s%N) - s) / 1000000))"
    '
    [[ "$output" == *"rc=0 "* ]]
    [ "${output##*ms=}" -lt 1000 ]
}
