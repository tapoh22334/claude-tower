#!/usr/bin/env bats
# Acceptance for 007-nav-new-session-prompt: Enter/i on a project row opens
# a one-line prompt; Enter with text starts a session there in the
# background with the text as Claude's first prompt and gives the list back
# at once. Test names equal the scenario names in
# value/007-nav-new-session-prompt/acceptance/007-nav-new-session-prompt.feature.
#
# The real claude is never started: CLAUDE_TOWER_PROGRAM points at a fake
# that writes its last argument (the prompt) to a file, on the per-run test sockets.

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

setup() {
    source_common
    setup_test_env
    PROJ="$BATS_TEST_TMPDIR/proj/alpha"
    mkdir -p "$PROJ"
    PROJ=$(cd "$PROJ" && pwd -P)
    ARGS_FILE="$BATS_TEST_TMPDIR/fake-args"
    FAKE="$BATS_TEST_TMPDIR/fake-claude"
    cat >"$FAKE" <<EOF
#!/usr/bin/env bash
printf '%s' "\${@: -1}" >"$ARGS_FILE.tmp" && mv "$ARGS_FILE.tmp" "$ARGS_FILE"
exec sleep 60
EOF
    chmod +x "$FAKE"
    export CLAUDE_TOWER_PROGRAM="$FAKE"
}

teardown() {
    teardown_test_env
}

# The list as the prompt sees it: one project row, no session yet.
# navigator-list.sh declares the row arrays, so it is sourced at test level:
# sourced inside a function those declarations would be local to it.
_fixture() {
    signal_view_update() { :; }
    signal_view_update_async() { :; }
    _flush_pending_view_signal() { :; }
    _return_from_subflow() { :; }
    sleep() { :; }
    TOWER_TERM_LINES=24
    TOWER_TERM_COLS=80
    tput() { return 1; }
    SESSION_IDS=("dir:$PROJ")
    SESSION_DIRS=("$PROJ")
    SESSION_DISPLAYS=("alpha ───")
    SESSION_HEADERS=("")
    BROKEN_START=-1
    NAV_SEARCH_QUERY=""
    NAV_SEARCH_MSG=""
    set_nav_selected "dir:$PROJ"
}

_tower_count() { session_tmux list-sessions -F '#{session_name}' 2>/dev/null | grep -c '^tower_' || true; }

@test "プロジェクト行で Enter を押すと、プロジェクト名を添えた入力欄が表示され、セッションはまだ作られない" {
    source "$NAV" 2>/dev/null || true
    _fixture
    local frames="$BATS_TEST_TMPDIR/frames"
    # Type, then Esc: every frame drawn while the prompt is open is kept.
    handle_project_key "" "$PROJ" 0 >"$frames" < <(printf 'fix it\033')
    grep -q "alpha❯ fix it▏" "$frames"
    [ "$(_tower_count)" -eq 0 ]
    [ "${#SESSION_IDS[@]}" -eq 1 ]
}

@test "指示を入力して Enter を押すと、シェルの起動を待たずに一覧に戻り、セッションが登録され、カーソルはプロジェクト行に残る" {
    # A pane whose shell never shows a prompt: a start that waited for it
    # would hold the list for seconds (twice the 3 s shell-ready wait).
    session_tmux new-session -d -s keeper "sleep 60"
    session_tmux set -g default-command "sleep 60"
    # Timed in a plain bash: bats' DEBUG trap slows every line it runs.
    run bash -c '
        source "$1" 2>/dev/null || true
        set +eu
        eval "$(declare -f _fixture | sed "1d")" >/dev/null 2>&1
        s=$(date +%s%N)
        handle_project_key "" "$2" 0 >/dev/null 2>&1 < <(printf "add tests\n")
        echo "ms=$((($(date +%s%N) - s) / 1000000))"
        echo "rows=${#SESSION_IDS[@]} id=${SESSION_IDS[1]} sel=$(get_nav_selected) idx=$NAV_NEW_INDEX"
    ' _ "$NAV" "$PROJ"
    echo "$output"
    local ms
    ms=$(sed -n 's/^ms=//p' <<<"$output")
    ((ms < 2000))
    [[ "$output" == *"rows=2 id=tower_"* ]]
    [[ "$output" == *"sel=dir:$PROJ idx=0"* ]]
    local id
    id=$(sed -n 's/.* id=\(tower_[^ ]*\) .*/\1/p' <<<"$output")
    session_tmux has-session -t "$id"
    load_metadata "$id"
    [ "$META_LAUNCH_DIR" = "$PROJ" ]
}

@test "入力した指示が、入力したとおりの文字で Claude Code の最初の指示として渡される" {
    source "$NAV" 2>/dev/null || true
    _fixture
    local text='「認証」の "テスト" を $HOME と `x` 込みで直して'
    handle_project_key "" "$PROJ" 0 >/dev/null < <(printf '%s\n' "$text")
    local n=100
    until [[ -f "$ARGS_FILE" ]] || ((n-- == 0)); do command sleep 0.1; done
    [ -f "$ARGS_FILE" ]
    [ "$(cat "$ARGS_FILE")" = "$text" ]
}

@test "Esc や空の入力欄での Backspace では、セッションを作らずに入力欄が閉じる" {
    source "$NAV" 2>/dev/null || true
    _fixture
    handle_project_key "" "$PROJ" 0 >/dev/null < <(printf 'abc\033')
    handle_project_key "" "$PROJ" 0 >/dev/null < <(printf '\177')
    [ "$(_tower_count)" -eq 0 ]
    [ "${#SESSION_IDS[@]}" -eq 1 ]
    [ "$(get_nav_selected)" = "dir:$PROJ" ]
    [ "$NAV_NEWP_PROMPT" -eq 0 ]
}

@test "空のまま Enter を押すと、指示なしのセッションが作られ、カーソルがその行へ移る" {
    source "$NAV" 2>/dev/null || true
    _fixture
    handle_project_key "" "$PROJ" 0 >/dev/null < <(printf '\n')
    [ "${#SESSION_IDS[@]}" -eq 2 ]
    local id="${SESSION_IDS[1]}"
    session_tmux has-session -t "$id"
    [ ! -e "$TOWER_METADATA_DIR/$id.prompt" ]
    [ "$(get_nav_selected)" = "$id" ]
    [ "$NAV_NEW_INDEX" -eq 1 ]
}

@test "ディレクトリが存在しないプロジェクトでは、入力欄を表示せずに案内を表示する" {
    source "$NAV" 2>/dev/null || true
    _fixture
    SESSION_IDS=(dir:/no/such/dir)
    SESSION_DIRS=(/no/such/dir)
    run handle_project_key "" /no/such/dir 0 </dev/null
    [ "$status" -eq 0 ]
    [[ "$output" == *"Directory not found"* ]]
    [[ "$output" != *"❯"* ]]
    [ "$(_tower_count)" -eq 0 ]
}

@test "複数行を貼り付けると、一つの指示としてセッションが一つだけ作られる" {
    source "$NAV" 2>/dev/null || true
    _fixture
    # The whole paste is already waiting when the first newline is read.
    handle_project_key "" "$PROJ" 0 >/dev/null < <(printf 'first line\nsecond line\nr\n')
    [ "$(_tower_count)" -eq 1 ]
    [ "${#SESSION_IDS[@]}" -eq 2 ]
    local n=100
    until [[ -f "$ARGS_FILE" ]] || ((n-- == 0)); do command sleep 0.1; done
    [ "$(cat "$ARGS_FILE")" = "first line second line r" ]
}
