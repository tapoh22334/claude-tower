#!/usr/bin/env bats
# Acceptance for 011-groups-conductor (#239), the parts without a screen: the
# record of groups, where a new session goes, and the notice a conductor gets
# when a session of its group is done. Test names equal the scenario names in
# value/011-groups-conductor/acceptance/011-groups-conductor.feature. The
# Navigator's scenarios are in test_acceptance_011_nav.bats.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
A="tower_aaaaaaaa-0000-4000-8000-0000000000a1"
B="tower_bbbbbbbb-0000-4000-8000-0000000000b2"
C="tower_cccccccc-0000-4000-8000-0000000000c3"

setup() {
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    export CLAUDE_TOWER_NOTICE_INTERVAL=1
    unset TMUX TMUX_PANE
    WORK="$CLAUDE_TOWER_TEST_ROOT/work"
    LOG="$CLAUDE_TOWER_TEST_ROOT/conductor.log"
    mkdir -p "$WORK"
    create_mock_metadata "$A" "lead"
    create_mock_metadata "$B" "child b"
    create_mock_metadata "$C" "child c"
    for id in "$A" "$B" "$C"; do create_mock_jsonl s "${id#tower_}" "$WORK" >/dev/null; done
}

teardown() {
    # A deliverer still waiting finds no notices once the registry is gone, and leaves.
    teardown_test_env
}

_new() { "$T" group new "$@" 2>/dev/null; }

_conductor_pane() {
    session_tmux new-session -d -s "$A" -x 160 -y 20 -c "$WORK" "'$TEST_DIR/fixtures/fake-conductor.sh' '$LOG' ${1:-}"
    screen_once_shown "$A" "❯" >/dev/null
}

# Wait up to $2 seconds (default 10) until the conductor's log holds $1.
_told() {
    local i
    for ((i = 0; i < ${2:-10} * 10; i++)); do
        grep -qF -- "$1" "$LOG" 2>/dev/null && return 0
        sleep 0.1
    done
    echo "log: $(cat "$LOG" 2>/dev/null)"
    return 1
}

_field() { "$T" list --json --id "$1" 2>/dev/null | grep -o "\"$2\":[^,}]*"; }

# --- the record -----------------------------------------------------------------

@test "グループを作ると id だけが出力され、一覧に名前の順で指揮者とセッションの数が表示される" {
    run --separate-stderr "$T" group new "Checkout v1.1" --conductor "$A"
    [ "$status" -eq 0 ]
    [[ "$output" =~ ^g_[0-9a-f]{8}$ ]]
    gid="$output"
    gid2=$(_new "Aquarium")
    "$T" group join "Checkout v1.1" --session "$B"
    run --separate-stderr "$T" group list
    [ "${lines[0]}" = "Aquarium"$'\t'"$gid2"$'\t'"-"$'\t'"0" ]
    [ "${lines[1]}" = "Checkout v1.1"$'\t'"$gid"$'\t'"$A (lead)"$'\t'"2" ]
    run --separate-stderr "$T" group list --json
    [ "$output" = "[{\"id\":\"$gid2\",\"name\":\"Aquarium\",\"conductor\":\"\",\"sessions\":[]},{\"id\":\"$gid\",\"name\":\"Checkout v1.1\",\"conductor\":\"$A\",\"sessions\":[\"$A\",\"$B\"]}]" ]
}

@test "誤った名前・グループ・セッションでは理由が表示され、記録は変わらない" {
    _new "G" --conductor "$A"
    before=$(cat "$TOWER_METADATA_DIR/groups.list")
    for args in "new G" "new G2 --conductor tower_nope" "join nope --session $B" "join G --session tower_nope" \
        "conductor nope --session $B" "rename nope X" "rm nope"; do
        # shellcheck disable=SC2086
        run --separate-stderr "$T" group $args
        [ "$status" -eq 1 ]
        [ -z "$output" ]
        [ -n "$stderr" ]
    done
    run "$T" group new "  "
    [ "$status" -ne 0 ]
    run "$T" group new
    [ "$status" -eq 2 ]
    [ "$(cat "$TOWER_METADATA_DIR/groups.list")" = "$before" ]
}

@test "セッションは 1 つのグループだけに属し、抜けるとどこにも属さない" {
    g1=$(_new "One")
    _new "Two"
    "$T" group join "$g1" --session "$B"
    "$T" group join "Two" --session "$B"
    [ "$(_field "$B" group)" = '"group":"Two"' ]
    [ "$("$T" list --group One)" = "" ]
    [ "$("$T" list --group Two)" = "$B" ]
    "$T" group leave --session "$B"
    [ "$(_field "$B" group)" = '"group":""' ]
}

@test "指揮者を替えると前の指揮者は子として残り、外すと指揮者がいなくなる" {
    g=$(_new "G" --conductor "$A")
    "$T" group conductor "G" --session "$B"
    [ "$(_field "$A" conductor)" = '"conductor":false' ]
    [ "$(_field "$A" group_id)" = "\"group_id\":\"$g\"" ]
    [ "$(_field "$B" conductor)" = '"conductor":true' ]
    "$T" group conductor "G" --clear
    [ "$(_field "$B" conductor)" = '"conductor":false' ]
    [ "$(_field "$B" group)" = '"group":"G"' ]
}

@test "指揮者が移る・抜ける・削除されると、指揮者の指定も外れる" {
    _new "G" --conductor "$A"
    _new "H"
    "$T" group join "H" --session "$A"
    [[ "$("$T" group list)" == *"G"$'\t'g_????????$'\t'"-"$'\t'"0"* ]]
    "$T" group conductor "G" --session "$B"
    "$T" group leave --session "$B"
    [[ "$("$T" group list)" == *"G"$'\t'g_????????$'\t'"-"$'\t'"0"* ]]
    "$T" group conductor "G" --session "$C"
    "$T" delete "$C" --force
    [[ "$("$T" group list)" == *"G"$'\t'g_????????$'\t'"-"$'\t'"0"* ]]
    [ ! -e "$TOWER_METADATA_DIR/$C.group" ]
}

@test "改名でき、セッションが残っているグループの削除は --force がなければ断られる" {
    g=$(_new "G" --conductor "$A")
    "$T" group rename "G" "New name"
    [[ "$("$T" group list)" == "New name"* ]]
    run --separate-stderr "$T" group rm "New name"
    [ "$status" -eq 1 ]
    run --separate-stderr "$T" group rm "$g" --force
    [ "$status" -eq 0 ]
    [ -z "$("$T" group list)" ]
    [ "$(_field "$A" group)" = '"group":""' ]
}

@test "同時に変えても、どの変更も失われない" {
    _new "G"
    local i pids=()
    for i in 1 2 3 4 5 6 7 8; do
        "$T" group new "N$i" >/dev/null 2>&1 3>&- &
        pids+=($!)
    done
    "$T" group join "G" --session "$A" >/dev/null 2>&1 3>&- &
    pids+=($!)
    "$T" group join "G" --session "$B" >/dev/null 2>&1 3>&- &
    pids+=($!)
    for i in "${pids[@]}"; do wait "$i"; done
    [ "$("$T" group list | wc -l)" -eq 9 ]
    [ "$("$T" list --group G | wc -l)" -eq 2 ]
}

# --- a new session ------------------------------------------------------------------

@test "--group で開始したセッションはそのグループに入り、--conductor で指揮者になる" {
    _new "G"
    id=$("$T" open "$WORK" --group G 2>/dev/null)
    [ "$(_field "$id" group)" = '"group":"G"' ]
    [ "$(_field "$id" conductor)" = '"conductor":false' ]
    export TOWER_PROJECTS_DIR="$CLAUDE_TOWER_TEST_ROOT/projects"
    mkdir -p "$TOWER_PROJECTS_DIR"
    id=$("$T" project new fresh --group G --conductor 2>/dev/null)
    [ "$(_field "$id" conductor)" = '"conductor":true' ]
}

@test "指揮者の中で開始したセッションは指揮者のグループに入り、--no-group と子の中では入らない" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    # Each opens from inside its own pane, where tower knows who is asking.
    _open_from() {
        session_tmux new-session -d -s "$1" -c "$WORK" \
            "'$T' open '$WORK' ${2:-} >'$CLAUDE_TOWER_TEST_ROOT/new.id' 2>/dev/null; touch '$CLAUDE_TOWER_TEST_ROOT/opened'; sleep 30"
        for _ in $(seq 100); do [ -e "$CLAUDE_TOWER_TEST_ROOT/opened" ] && break; sleep 0.1; done
        rm "$CLAUDE_TOWER_TEST_ROOT/opened"
        session_tmux kill-session -t "=$1"
        cat "$CLAUDE_TOWER_TEST_ROOT/new.id"
    }
    id=$(_open_from "$A")
    [ "$(_field "$id" group)" = '"group":"G"' ]
    [ "$(_field "$id" conductor)" = '"conductor":false' ]
    id=$(_open_from "$A" --no-group)
    [ "$(_field "$id" group)" = '"group":""' ]
    id=$(_open_from "$B")
    [ "$(_field "$id" group)" = '"group":""' ]
}

@test "存在しないグループを指定すると、セッションもディレクトリも作られない" {
    export TOWER_PROJECTS_DIR="$CLAUDE_TOWER_TEST_ROOT/projects"
    mkdir -p "$TOWER_PROJECTS_DIR"
    before=$(ls "$TOWER_METADATA_DIR" | grep -v 'log$')
    run --separate-stderr "$T" open "$WORK" --group nope
    [ "$status" -eq 1 ]
    run --separate-stderr "$T" project new fresh --group nope
    [ "$status" -eq 1 ]
    [ ! -e "$TOWER_PROJECTS_DIR/fresh" ]
    [ "$(ls "$TOWER_METADATA_DIR" | grep -v 'log$')" = "$before" ]
}

# --- the notice ----------------------------------------------------------------------

@test "子が完了になると、10 秒以内に名前・id・報告の URL を含む 1 行が指揮者に届く" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    _conductor_pane
    "$T" done --session "$B" --summary "目的: x
結果: [#12](https://example.com/issues/12) に書いた(https://example.com/pr/3)。" 2>/dev/null
    _told "[tower] Session \"child b\" in group \"G\" is done. Report: https://example.com/pr/3 Summary: tower done --show --session $B"
    [ "$(wc -l <"$LOG")" -eq 1 ]
    sleep 1.5
    [ "$(wc -l <"$LOG")" -eq 1 ]
    ! ls "$TOWER_METADATA_DIR"/g_*.notices 2>/dev/null
}

@test "指揮者自身の完了・指揮者がした完了・完了済みの子・グループのない子では知らせない" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    "$T" done --session "$A" --summary x 2>/dev/null
    "$T" done --session "$C" --summary x 2>/dev/null
    "$T" done --session "$A" --clear 2>/dev/null
    # The conductor marks a child done itself.
    session_tmux new-session -d -s "$A" -c "$WORK" "'$T' done --session '$B' --summary x; sleep 30"
    for _ in $(seq 100); do [ -e "$TOWER_METADATA_DIR/$B.done" ] && break; sleep 0.1; done
    [ -e "$TOWER_METADATA_DIR/$B.done" ]
    sleep 0.5
    session_tmux kill-session -t "=$A"
    # Marked again with another summary: not newly done.
    "$T" done --session "$B" --summary y 2>/dev/null
    ! ls "$TOWER_METADATA_DIR"/g_*.notices 2>/dev/null
}

@test "確認の画面・入力の途中・完了の印の間は保存され、なくなるとまとめて 1 回で届く" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    "$T" group join "G" --session "$C"
    _conductor_pane ask
    "$T" done --session "$B" --summary x 2>/dev/null
    sleep 2
    [ ! -s "$LOG" ]
    # The person answers, then starts typing.
    session_tmux send-keys -t "=$A:" 1 Enter
    session_tmux send-keys -t "=$A:" -l "half a sen"
    "$T" done --session "$C" --summary x 2>/dev/null
    sleep 2.5
    run cat "$LOG"
    [ "$output" = "answer:1" ]
    # The draft is finished and sent, but the conductor is marked done.
    mark_session_done "$A" "finished"
    session_tmux send-keys -t "=$A:" -l "tence"
    session_tmux send-keys -t "=$A:" Enter
    _told "half a sentence"
    sleep 2
    [ "$(wc -l <"$LOG")" -eq 2 ]
    [ -e "$TOWER_METADATA_DIR/$A.done" ]
    clear_session_done "$A"
    _told "child c" 15
    run cat "$LOG"
    [ "${#lines[@]}" -eq 4 ]
    [[ "${lines[2]}" == *"child b"* && "${lines[3]}" == *"child c"* ]]
}

@test "休眠中の指揮者には、復元したあとに届く" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    CLAUDE_TOWER_NOTICE_MAX=0 "$T" done --session "$B" --summary x 2>/dev/null
    sleep 1
    [ -s "$(ls "$TOWER_METADATA_DIR"/g_*.notices)" ]
    export CLAUDE_TOWER_PROGRAM="$TEST_DIR/fixtures/fake-conductor.sh $LOG #"
    "$T" restore "$A" >/dev/null 2>&1
    _told "child b" 20
}

@test "tower done は、知らせを送れなくても 1 秒以内に完了にして終わる" {
    _new "G" --conductor "$A"
    "$T" group join "G" --session "$B"
    "$T" group join "G" --session "$C"
    # The same command without a conductor to tell, as the baseline of this machine.
    local t0 t1 t2 out
    t0=$(date +%s%N)
    "$T" done --session "$A" --summary x >/dev/null 2>&1
    t1=$(date +%s%N)
    out=$("$T" done --session "$B" --summary x 2>/dev/null)
    t2=$(date +%s%N)
    [ "$out" = "$B" ]
    [ -e "$TOWER_METADATA_DIR/$B.done" ]
    echo "alone: $(((t1 - t0) / 1000000)) ms, with a notice: $(((t2 - t1) / 1000000)) ms"
    ((t2 - t1 < (t1 - t0) + 1000000000))
}

@test "記録と知らせに Claude Code の言葉がなく、help と README と tower スキルに使い方がある" {
    ! grep -nE '(^|[^a-z])/[a-z]+-[a-z]+|SKILL|[Cc]laude' "$PROJECT_ROOT/tmux-plugin/scripts/group.sh"
    _notice_text_set "G" "tower_x"$'\t'"n"$'\t'""
    [[ "$NOTICE_TEXT" != *[Cc]laude* ]]
    run "$T" help
    [[ "$output" == *"group "*"conductor GROUP"* ]]
    grep -q 'tower group new' "$PROJECT_ROOT/README.md"
    grep -q 'by group' "$PROJECT_ROOT/README.md"
    grep -q 'group new' "$PROJECT_ROOT/skills/tower/SKILL.md"
}
