#!/usr/bin/env bats
# The folder-trust dialog (#194): Tower answers it for folders inside the
# trusted roots and leaves it, reported as needs_approval, everywhere else.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
FAKE="$PROJECT_ROOT/tests/fixtures/fake-claude-trust.sh"

setup() {
    source_common
    setup_test_env
    ROOT="$BATS_TEST_TMPDIR/working"
    mkdir -p "$ROOT/repo" "$BATS_TEST_TMPDIR/elsewhere"
    export CLAUDE_TOWER_TRUST_DIRS="$ROOT"
}

teardown() {
    teardown_test_env
}

_pane() { cat "${BATS_TEST_DIRNAME}/fixtures/panes/$1.txt"; }

# --- recognising the dialog ---------------------------------------------

@test "trust: the dialog as Claude 2.1.336 draws it is recognised" {
    pane_shows_trust_dialog "$(_pane trust-dialog)"
}

@test "trust: the dialog as Claude 2.1.358 draws it, footer in lower case, is recognised" {
    pane_shows_trust_dialog "$(_pane trust-dialog-2.1.358)"
}

@test "trust: a dialog that would trust the whole repository is recognised, not answered" {
    SCREEN=""
    SCREEN=$(_pane trust-dialog-2.1.358)
    SCREEN="${SCREEN/this folder$'\n'$'\n' enter/this folder and its repository$'\n'$'\n' enter}"
    [[ "$SCREEN" == *"and its repository"* ]]
    pane_shows_trust_dialog "$SCREEN"
    [ "$(classify_pane_wait "$(grep -v '^$' <<<"$SCREEN")")" = permission ]
    _trust_capture() { printf '%s\n' "$SCREEN"; }
    session_tmux() {
        [[ "$1" == send-keys ]] && echo pressed >>"$BATS_TEST_TMPDIR/keys"
        return 0
    }
    find_session_jsonl() { return 1; }
    TOWER_TRUST_WATCH_SECS=3 run watch_trust_dialog "tower_repo" "$ROOT/repo"
    [ "$status" -eq 1 ]
    [ ! -e "$BATS_TEST_TMPDIR/keys" ]
}

@test "trust: a conversation quoting the dialog is not taken for it" {
    run pane_shows_trust_dialog "● The dialog offers \"Yes, I trust this folder\" and No, exit.
 Enter to confirm · Esc to cancel was its footer.
────────
❯ 
────────
  ⏵⏵ auto mode on"
    [ "$status" -ne 0 ]
}

@test "trust: the dialog is a permission wait, so attention is needs_approval" {
    [ "$(classify_pane_wait "$(_pane trust-dialog | grep -v '^$' | tail -n 8)")" = permission ]
    create_mock_metadata "tower_44444444-4444-4444-8444-444444444444"
    session_attention "tower_44444444-4444-4444-8444-444444444444" active "$(_pane trust-dialog)"
    [ "$ATTENTION" = needs_approval ]
}

@test "trust: a session still starting behind the dialog is needs_approval, not working" {
    session_attention "tower_44444444-4444-4444-8444-444444444444" starting "$(_pane trust-dialog)"
    [ "$ATTENTION" = needs_approval ]
    session_attention "tower_44444444-4444-4444-8444-444444444444" starting "starting up"
    [ "$ATTENTION" = working ]
}

# --- which folders are trusted ------------------------------------------

@test "trust: folders inside a root are in scope, the root itself too" {
    trust_dir_in_scope "$ROOT/repo"
    trust_dir_in_scope "$ROOT"
}

@test "trust: folders outside, or escaping by .. or a link, are not" {
    run trust_dir_in_scope "$BATS_TEST_TMPDIR/elsewhere"
    [ "$status" -ne 0 ]
    run trust_dir_in_scope "$ROOT/../elsewhere"
    [ "$status" -ne 0 ]
    ln -s "$BATS_TEST_TMPDIR/elsewhere" "$ROOT/link"
    run trust_dir_in_scope "$ROOT/link"
    [ "$status" -ne 0 ]
    mkdir -p "$BATS_TEST_TMPDIR/working-not"
    run trust_dir_in_scope "$BATS_TEST_TMPDIR/working-not"
    [ "$status" -ne 0 ]
}

@test "trust: an empty CLAUDE_TOWER_TRUST_DIRS trusts nothing, and / is never a root" {
    CLAUDE_TOWER_TRUST_DIRS="" run trust_dir_in_scope "$ROOT/repo"
    [ "$status" -ne 0 ]
    CLAUDE_TOWER_TRUST_DIRS="/" run trust_dir_in_scope "$ROOT/repo"
    [ "$status" -ne 0 ]
}

@test "trust: the default root is ~/working" {
    mkdir -p "$BATS_TEST_TMPDIR/home/working/r"
    run env -u CLAUDE_TOWER_TRUST_DIRS HOME="$BATS_TEST_TMPDIR/home" bash -c \
        "source '$PROJECT_ROOT/tmux-plugin/lib/trust-dialog.sh'; trust_dir_in_scope '$BATS_TEST_TMPDIR/home/working/r'"
    [ "$status" -eq 0 ]
    run env -u CLAUDE_TOWER_TRUST_DIRS HOME="$BATS_TEST_TMPDIR/home" bash -c \
        "source '$PROJECT_ROOT/tmux-plugin/lib/trust-dialog.sh'; trust_dir_in_scope '$BATS_TEST_TMPDIR/home'"
    [ "$status" -ne 0 ]
}

# --- tower open against a program that starts at the dialog --------------

@test "trust: open --wait in a trusted root answers the dialog and the prompt is delivered" {
    export CLAUDE_TOWER_PROGRAM="$FAKE $CLAUDE_PROJECTS_DIR"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" open "$ROOT/repo" --prompt 'hello there' --wait
    [ "$status" -eq 0 ]
    [ "${lines[1]}" = delivered ]
    local id="${lines[0]}"
    grep -q 'hello there' "$CLAUDE_PROJECTS_DIR/fake/${id#tower_}.jsonl"
}

@test "trust: open --wait outside the roots leaves the dialog and reports needs_approval" {
    export CLAUDE_TOWER_PROGRAM="$FAKE $CLAUDE_PROJECTS_DIR"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" open "$BATS_TEST_TMPDIR/elsewhere" --prompt 'hello' --wait
    [ "$status" -eq 0 ]
    [ "${lines[1]}" = needs_approval ]
    local id="${lines[0]}"
    [ ! -e "$CLAUDE_PROJECTS_DIR/fake/${id#tower_}.jsonl" ]
    # Still on screen for the person, and Claude has not been told "No, exit".
    sleep 1
    pane_shows_trust_dialog "$(session_tmux capture-pane -p -t "=$id:")"
}

@test "trust: open without --wait still prints only the id" {
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" open "$ROOT/repo" --prompt 'x'
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
}

@test "trust: Enter is sent once, even when the dialog is slow to go away" {
    export CLAUDE_TOWER_PROGRAM="$FAKE $CLAUDE_PROJECTS_DIR --lag"
    run --separate-stderr env -u TMUX -u TMUX_PANE "$T" open "$ROOT/repo" --prompt 'hi' --wait
    [ "${lines[1]}" = delivered ]
    [ "$(grep -c ENTER "$CLAUDE_PROJECTS_DIR/keys.log")" -eq 1 ]
    grep -q 'ENTER sel=1' "$CLAUDE_PROJECTS_DIR/keys.log"
}

@test "trust: a restored session is answered too, though its transcript already exists" {
    local uuid="55555555-5555-4555-8555-555555555555"
    create_mock_metadata "tower_$uuid"
    local old
    old=$(create_mock_jsonl s "$uuid" "$ROOT/repo")
    touch -d '1 hour ago' "$old"
    export CLAUDE_TOWER_PROGRAM="$FAKE $CLAUDE_PROJECTS_DIR"
    # Through the CLI: TOWER_PROGRAM is fixed when common.sh is sourced.
    run --separate-stderr env -u TMUX -u TMUX_PANE -u TOWER_START_DETACH "$T" restore "tower_$uuid"
    [ "$status" -eq 0 ]
    local i
    for ((i = 0; i < 50; i++)); do
        grep -q 'ENTER sel=1' "$CLAUDE_PROJECTS_DIR/keys.log" 2>/dev/null && break
        sleep 0.2
    done
    grep -q 'ENTER sel=1' "$CLAUDE_PROJECTS_DIR/keys.log"
}
