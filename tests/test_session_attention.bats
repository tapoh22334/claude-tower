#!/usr/bin/env bats
# session_attention (#174): one answer to "does this session need a person",
# from the same pane fixtures the busy detection is tested on.

bats_require_minimum_version 1.5.0
load 'test_helper'

UUID="44444444-4444-4444-8444-444444444444"

setup() {
    source_common
    setup_test_env
    export CLAUDE_LIVE_SESSIONS_DIR="${BATS_TEST_TMPDIR}/live-sessions"
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR"
    create_mock_metadata "tower_$UUID"
    create_mock_jsonl s "$UUID" "$CLAUDE_TOWER_TEST_ROOT" >/dev/null
}

teardown() {
    teardown_test_env
}

_pane() { cat "${BATS_TEST_DIRNAME}/fixtures/panes/$1.txt"; }

@test "attention: Claude in a turn is working" {
    session_attention "tower_$UUID" busy "$(_pane main-working-no-agent)"
    [ "$ATTENTION" = working ]
}

@test "attention: a turn that ended with a background shell running is background, not needs_reply" {
    session_attention "tower_$UUID" busy "$(_pane background-shell-only)"
    [ "$ATTENTION" = background ]
    [ "$ATTENTION_SHELLS" -ge 1 ]
}

@test "attention: an idle prompt with nothing running is needs_reply" {
    session_attention "tower_$UUID" active "$(_pane background-shell-only | sed 's/ · [0-9]* shells\{0,1\}//')"
    [ "$ATTENTION" = needs_reply ]
    [ "$ATTENTION_SHELLS" -eq 0 ]
}

@test "attention: a permission prompt is needs_approval, even with a shell running" {
    session_attention "tower_$UUID" busy "$(_pane background-shell-only)
 Do you want to make this edit to foo.sh?
 ❯ 1. Yes
   2. No, and tell Claude what to do differently"
    [ "$ATTENTION" = needs_approval ]
}

@test "attention: a reply asking 'do you want …?' at the input box is needs_reply (#195)" {
    session_attention "tower_$UUID" active "$(_pane idle-reply-asks-do-you-want)"
    [ "$ATTENTION" = needs_reply ]
}

@test "attention: a real permission prompt is needs_approval" {
    session_attention "tower_$UUID" active "$(_pane permission-prompt)"
    [ "$ATTENTION" = needs_approval ]
}

@test "attention: a permission prompt whose choices wrap above the last 8 lines is needs_approval (#195)" {
    session_attention "tower_$UUID" active "$(_pane permission-prompt |
        sed 's/^   \([234]\)\. \(.*\)/   \1. \2\n      (wrapped)\n      (wrapped)/')"
    [ "$ATTENTION" = needs_approval ]
}

@test "attention: a numbered question is needs_approval" {
    session_attention "tower_$UUID" active "Which one?
❯ 1. The first
  2. The second"
    [ "$ATTENTION" = needs_approval ]
}

@test "attention: states without a pane map directly" {
    session_attention "tower_$UUID" dormant
    [ "$ATTENTION" = dormant ]
    session_attention "tower_$UUID" dead
    [ "$ATTENTION" = broken ]
    session_attention "tower_$UUID" lost
    [ "$ATTENTION" = broken ]
    session_attention "tower_$UUID" starting
    [ "$ATTENTION" = working ]
}

@test "attention: the globals reset between calls" {
    session_attention "tower_$UUID" busy "$(_pane background-shell-only)"
    session_attention "tower_$UUID" dormant
    [ "$ATTENTION_SHELLS" -eq 0 ]
    [ "$ATTENTION_AGENTS" -eq 0 ]
}

@test "attention: an empty screen does not abort a set -e caller" {
    run bash -c 'set -euo pipefail; source "$1/tmux-plugin/lib/common.sh"; set -euo pipefail
        session_attention "tower_$2" active ""; echo "got=$ATTENTION"' _ "$PROJECT_ROOT" "$UUID"
    [ "$status" -eq 0 ]
    [[ "$output" == *"got=needs_reply"* ]]
}
