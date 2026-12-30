#!/usr/bin/env bash
# Test helper for bats tests

# Get the directory of the test file
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$TEST_DIR")"

# Set up test environment.
#
# Namespaced per bats run. This used to be a single shared tests/tmp/metadata
# for every file, so two runs at once — a second developer, an editor task, an
# agent — deleted each other's fixtures mid-test. The symptom was failures
# that moved: nine in one run, three completely different ones in the next,
# none reproducible when the file was run alone.
export CLAUDE_TOWER_TEST_RUN_ID="${BATS_RUN_TMPDIR:-$$}"
export CLAUDE_TOWER_TEST_ROOT="${TEST_DIR}/tmp/run-${CLAUDE_TOWER_TEST_RUN_ID##*/}"
# tests/setup_suite.bash rebuilds this path to remove it after the run; keep
# the two in step.
export CLAUDE_TOWER_METADATA_DIR="${CLAUDE_TOWER_TEST_ROOT}/metadata"
# The Navigator's shared state (cursor, caller, owner, list cache) too. It
# defaulted to the real /tmp/claude-tower, so a test run with a Navigator open
# wiped the user's cursor and caller file (and the live Navigator's owner claim
# made move_selection/go_first/go_last fail for the tests) — #41.
export CLAUDE_TOWER_NAV_STATE_DIR="${CLAUDE_TOWER_TEST_ROOT}/nav-state"
# The `:` run record (lib/quick-cmd.sh); unset, the list would read the real one.
export CLAUDE_TOWER_QUICK_CMD_DIR="${CLAUDE_TOWER_TEST_ROOT}/quick"
# The profile definitions (lib/profiles.sh); unset, tests would read/write the
# user's real ~/.claude-tower/profiles.
export CLAUDE_TOWER_PROFILE_DIR="${CLAUDE_TOWER_TEST_ROOT}/profiles"

# Keep tests off the sockets a real Tower is using, and off the real claude.
#
# Six test files start sessions without naming a socket. Without these they
# land on the user's own session server and stay there: a run of
# test_tower_add_args.bats once left fourteen live claude processes behind,
# showing up in the Navigator under an "unknown" group because they had
# sessions but no registry entry. Note the name — CLAUDE_TOWER_PROGRAM is the
# input; TOWER_PROGRAM is the readonly value derived from it and setting that
# one does nothing.
export CLAUDE_TOWER_SESSION_SOCKET="${CLAUDE_TOWER_SESSION_SOCKET:-tower-test-${CLAUDE_TOWER_TEST_RUN_ID##*/}}"
export CLAUDE_TOWER_NAV_SOCKET="${CLAUDE_TOWER_NAV_SOCKET:-tower-test-nav-${CLAUDE_TOWER_TEST_RUN_ID##*/}}"
export CLAUDE_TOWER_PROGRAM="${CLAUDE_TOWER_PROGRAM:-sleep 30}"
# Drop every TOWER_* the caller brought. A shell inside a session Tower
# restored inherited TOWER_START_DETACH and TOWER_NAV_PANE from the restore;
# left set, every start under test typed in the background and the tests
# that read what was typed saw nothing (#167). CI has none of these, so the
# suite starts from none of them too. Tests that need one set it themselves.
# shellcheck disable=SC2046
unset $(compgen -v TOWER_)

# Pin the terminal geometry every test sees.
#
# Rendering code asks tput for the size, and tput needs a controlling
# terminal. Under bats there isn't one, so the answer depends on $TERM and on
# how the run was launched — and it varies between runs. That made rendering
# tests nondeterministic in a way that reads as flakiness rather than failure:
# test_coverage_gaps_9.bats reported 15, 14, 16 and 13 of a declared 17 tests
# across four consecutive runs, the missing ones vanishing without a verdict.
# Fixing the size makes every rendering assertion reproducible.
export TOWER_TERM_COLS="${TOWER_TERM_COLS:-80}"
export TOWER_TERM_LINES="${TOWER_TERM_LINES:-24}"

# tower list --json keeps its answer for a few seconds (#170). Tests change
# the sessions and list again within that time, so the cache is off unless a
# test of the cache turns it on.
export CLAUDE_TOWER_LIST_JSON_TTL="${CLAUDE_TOWER_LIST_JSON_TTL:-0}"

# A done session is stopped by a background process a minute later (#271).
# Off for every test but those of it: it would outlive the test that marked one.
export CLAUDE_TOWER_STOP_DONE="${CLAUDE_TOWER_STOP_DONE:-0}"

# The Navigator skips its own rebuilds while no terminal is attached (#226).
# The integration and e2e tests drive detached Navigators and wait for those
# rebuilds, so they rebuild regardless; the tests of the skip stub
# _nav_has_client.
export CLAUDE_TOWER_NAV_IDLE_REBUILD="${CLAUDE_TOWER_NAV_IDLE_REBUILD:-1}"

# Source the common library (without strict mode for testing)
#
# common.sh installs its own `trap ... EXIT` (spinner cleanup) and
# `trap ... ERR` (error logging) handlers, meant for interactive script
# usage. Bats relies on its own EXIT trap (bats_teardown_trap) to detect
# test completion; if common.sh's sourcing clobbers it, bats silently loses
# track of the test (it never emits `ok`/`not ok` — see BW01). Save and
# restore both traps around the source so bats' machinery survives.
source_common() {
    local saved_exit_trap saved_err_trap
    saved_exit_trap="$(trap -p EXIT)"
    saved_err_trap="$(trap -p ERR)"

    # Temporarily disable strict mode for sourcing
    set +euo pipefail
    source "$PROJECT_ROOT/tmux-plugin/lib/common.sh"
    set -euo pipefail

    if [[ -n "$saved_exit_trap" ]]; then
        eval "$saved_exit_trap"
    else
        trap - EXIT
    fi
    if [[ -n "$saved_err_trap" ]]; then
        eval "$saved_err_trap"
    else
        trap - ERR
    fi
}

# Set up test fixtures
setup_test_env() {
    mkdir -p "$CLAUDE_TOWER_METADATA_DIR"
    mkdir -p "$CLAUDE_PROJECTS_DIR"
    mkdir -p "$CLAUDE_TOWER_NAV_STATE_DIR"
    mkdir -p "$CLAUDE_TOWER_PROFILE_DIR"
}

# Clean up test fixtures.
#
# Only this run's directory. Removing tests/tmp wholesale would delete the
# fixtures of any other bats run in flight.
teardown_test_env() {
    [[ -n "${CLAUDE_TOWER_TEST_ROOT:-}" ]] && rm -rf "$CLAUDE_TOWER_TEST_ROOT"
    # Take the run's own tmux servers with it. Anything a test started is on
    # these sockets and nowhere near the user's.
    if [[ "${CLAUDE_TOWER_SESSION_SOCKET:-}" == tower-test-* ]]; then
        TMUX= tmux -L "$CLAUDE_TOWER_SESSION_SOCKET" kill-server 2>/dev/null || true
    fi
    if [[ "${CLAUDE_TOWER_NAV_SOCKET:-}" == tower-test-* ]]; then
        TMUX= tmux -L "$CLAUDE_TOWER_NAV_SOCKET" kill-server 2>/dev/null || true
    fi
    return 0
}

# Print a session's screen once it shows NEEDLE (up to 5 s), or the last
# screen if it never does, so the caller's assertion reports what was there.
#
# The shell echoes a sent command line a few characters at a time, and a long
# one (a prompt file's absolute path) can still be half drawn 0.5 s later. A
# fixed sleep before capture-pane made these tests fail at random (#118). Pick
# a NEEDLE near the end of the line, so a half-drawn line never matches.
screen_once_shown() {
    local id="$1" needle="$2" screen="" i
    for ((i = 0; i < 50; i++)); do
        screen=$(session_tmux capture-pane -p -J -S -50 -t "$id")
        [[ "$screen" == *"$needle"* ]] && break
        sleep 0.1
    done
    printf '%s' "$screen"
}

# Create a mock metadata file (new minimal format)
create_mock_metadata() {
    local session_id="$1"
    local session_name="${2:-}"
    {
        [[ -n "$session_name" ]] && echo "session_name=${session_name}"
        echo "created_at=$(date -Iseconds)"
    } > "${CLAUDE_TOWER_METADATA_DIR}/${session_id}.meta"
}

# Mock tmux command for testing
mock_tmux() {
    # Create a mock tmux function that can be customized per test
    :
}

# --- claude-sessions fixtures ---
export CLAUDE_PROJECTS_DIR="${CLAUDE_TOWER_TEST_ROOT}/claude-projects"

# Create a fixture transcript.
# $1 slug dir name, $2 session uuid, $3 cwd value ("" to omit cwd lines entirely)
create_mock_jsonl() {
    local slug="$1" uuid="$2" cwd="${3:-}"
    local dir="${CLAUDE_PROJECTS_DIR}/${slug}"
    mkdir -p "$dir"
    local f="${dir}/${uuid}.jsonl"
    # First line mimics real data: no cwd (queue-operation)
    echo '{"type":"queue-operation","op":"enqueue"}' > "$f"
    if [[ -n "$cwd" ]]; then
        printf '{"type":"user","cwd":"%s","message":{"role":"user"}}\n' "$cwd" >> "$f"
        printf '{"type":"assistant","cwd":"%s","message":{"role":"assistant"}}\n' "$cwd" >> "$f"
    fi
    echo "$f"
}

# Create an empty-shell transcript (no user/assistant lines)
create_empty_jsonl() {
    local slug="$1" uuid="$2"
    local dir="${CLAUDE_PROJECTS_DIR}/${slug}"
    mkdir -p "$dir"
    local f="${dir}/${uuid}.jsonl"
    echo '{"type":"queue-operation","op":"enqueue"}' > "$f"
    echo "$f"
}
