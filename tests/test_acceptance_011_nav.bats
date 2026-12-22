#!/usr/bin/env bats
# Acceptance for 011-groups-conductor (#239), the Navigator's part: the real
# list loop in a tmux pane on the per-run test sockets, driven by real keys
# and read off the screen. Test names equal the scenario names in
# value/011-groups-conductor/acceptance/011-groups-conductor.feature.

bats_require_minimum_version 1.5.0
load 'test_helper'

T="$PROJECT_ROOT/tmux-plugin/scripts/tower.sh"
NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"
LEAD="tower_aaaaaaaa-0000-4000-8000-0000000000a1"
KID="tower_bbbbbbbb-0000-4000-8000-0000000000b2"
KID2="tower_cccccccc-0000-4000-8000-0000000000c3"
LONE="tower_dddddddd-0000-4000-8000-0000000000d4"

setup() {
    export TOWER_TERM_COLS="" TOWER_TERM_LINES=""
    unset TOWER_TERM_COLS TOWER_TERM_LINES
    export CLAUDE_TOWER_PROGRAM="sleep 60"
    source_common
    setup_test_env
    export CLAUDE_HISTORY_FILE="$CLAUDE_TOWER_TEST_ROOT/no-history.jsonl"
    unset TMUX TMUX_PANE
    ALPHA="$BATS_TEST_TMPDIR/w/alpha"
    BETA="$BATS_TEST_TMPDIR/w/beta"
    mkdir -p "$ALPHA" "$BETA"
    ALPHA=$(cd "$ALPHA" && pwd -P)
    BETA=$(cd "$BETA" && pwd -P)
    _session "$LEAD" "the lead" "$ALPHA"
    _session "$KID" "first child" "$ALPHA"
    _session "$KID2" "second child" "$BETA"
    _session "$LONE" "loner" "$BETA"
}

teardown() {
    teardown_test_env
}

# A dormant session $1 named $2 in directory $3.
_session() {
    create_mock_metadata "$1" "$2"
    create_mock_jsonl "${3//\//-}" "${1#tower_}" "$3" >/dev/null
}

_groups() {
    "$T" group new "Zebra" --conductor "$LEAD" >/dev/null 2>&1
    "$T" group join "Zebra" --session "$KID" 2>/dev/null
    "$T" group join "Zebra" --session "$KID2" 2>/dev/null
    "$T" group new "Empty" >/dev/null 2>&1
}

_nav_open() {
    nav_tmux new-session -d -s "$TOWER_NAV_SESSION" -x "${1:-72}" -y "${2:-30}" "$NAV"
    _see "second child"
}

_screen() { nav_tmux capture-pane -p -t "=$TOWER_NAV_SESSION:"; }
_key() { nav_tmux send-keys -t "=$TOWER_NAV_SESSION:" "$@"; }
# The row the cursor is on: the one in reverse video, below the tab line.
_cursor() {
    nav_tmux capture-pane -e -p -t "=$TOWER_NAV_SESSION:" | sed 1,2d | grep $'\033\[7m' |
        sed -E $'s/\033\\[[0-9;]*m//g; s/^ *//; s/ *$//'
}
# Wait up to $2 seconds (default 8) until the screen shows $1.
_see() {
    local i
    for ((i = 0; i < ${2:-8} * 10; i++)); do
        [[ "$(_screen)" == *"$1"* ]] && return 0
        sleep 0.1
    done
    echo "never saw [$1]:"
    _screen
    return 1
}
_gone() {
    local i
    for ((i = 0; i < 80; i++)); do
        [[ "$(_screen)" != *"$1"* ]] && return 0
        sleep 0.1
    done
    echo "still there [$1]:"
    _screen
    return 1
}
_on() {
    local i
    for ((i = 0; i < 50; i++)); do
        [[ "$(_cursor)" == *"$1"* ]] && return 0
        sleep 0.1
    done
    echo "cursor on [$(_cursor)], wanted [$1]"
    _screen
    return 1
}
# Move down (or $2 = k: up) until the cursor is on $1.
_to() {
    local i
    for ((i = 0; i < 40; i++)); do
        [[ "$(_cursor)" == *"$1"* ]] && return 0
        _key "${2:-j}"
        sleep 0.15
    done
    echo "never reached [$1]"
    _screen
    return 1
}
_field() { "$T" list --json --id "$1" 2>/dev/null | grep -o "\"$2\":[^,}]*"; }

@test "v を押すと、グループ・プロジェクト・セッションの三段で並び、指揮者は見出しの行に出る" {
    _groups
    _nav_open
    [[ "$(_screen)" != *"by group"* ]]
    _key v
    _see "by group" 1
    run _screen
    # Groups by name, then the sessions in no group; blank lines between.
    [[ "${lines[2]}" == "Empty  (no sessions)" ]]
    [[ "${lines[3]}" =~ ^"Zebra  ⚑ ○ the lead" ]]
    [[ "${lines[4]}" == "  alpha" ]]
    [[ "${lines[5]}" == "    ○ first child"* ]]
    [[ "${lines[6]}" == "  beta" ]]
    [[ "${lines[7]}" == "    ○ second child"* ]]
    [[ "${lines[8]}" == "No group" ]]
    [[ "${lines[9]}" == "  beta" ]]
    [[ "${lines[10]}" == "    ○ loner"* ]]
    # The conductor is not listed again.
    [ "$(grep -c "the lead" <<<"$output")" -eq 1 ]
    # And back.
    _key v
    _gone "by group"
    run _screen
    [[ "${lines[2]}" == "alpha ─"* ]]
}

@test "並べ方を替えてもカーソルは同じセッションにあり、続けて押すと元の行に戻り、開き直しても保たれる" {
    _groups
    _nav_open
    _to "second child"
    _key v
    _see "by group"
    _on "second child"
    # Another group's project row, and back to the same row.
    _to "alpha" k
    _key v
    _gone "by group"
    _on "alpha ─"
    _key v
    _see "by group"
    _on "alpha"
    # A heading that is not a session: the first session under it.
    _to "No group"
    _key v
    _gone "by group"
    _on "loner"
    _key v
    _see "by group"
    _on "No group"
    nav_tmux kill-server
    sleep 0.3
    _nav_open
    _see "by group" 2
    _on "No group"
}

@test "見出しの行で Enter を押すと、指揮者のセッションが開く" {
    _groups
    _nav_open
    _key v
    _to "Zebra"
    [ "$(get_nav_selected)" = "$LEAD" ]
    _key Enter
    local i
    for ((i = 0; i < 80; i++)); do
        session_tmux has-session -t "=$LEAD" 2>/dev/null && break
        sleep 0.1
    done
    session_tmux has-session -t "=$LEAD"
    ! session_tmux has-session -t "=$KID"
}

@test "グループの中で作ったセッションはそのグループに入り、No group の下では入らない" {
    _groups
    _nav_open
    _key v
    _to "second child"
    _key k
    _on "beta"
    _key Enter
    _see "beta → Zebra❯"
    _key "do this" Enter
    # Seated in the group at once, before the session exists.
    _see "ating…" 5 || _see "starting" 5
    local i id=""
    for ((i = 0; i < 100; i++)); do
        id=$("$T" list --group Zebra 2>/dev/null | grep -vxF -e "$LEAD" -e "$KID" -e "$KID2") && break
        sleep 0.1
    done
    [ "$(_field "$id" group)" = '"group":"Zebra"' ]
    [ "$(_field "$id" conductor)" = '"conductor":false' ]
    _to "No group"
    _key j
    _on "beta"
    _key Enter
    _see "beta❯"
    _key "do that" Enter
    for ((i = 0; i < 100; i++)); do
        [ "$("$T" list 2>/dev/null | wc -l)" -eq 6 ] && break
        sleep 0.1
    done
    [ "$("$T" list | wc -l)" -eq 6 ]
    [ "$("$T" list --group Zebra | wc -l)" -eq 4 ]
}

@test "指揮者のいない見出しと No group では、できることが 1 行で表示され、空のグループは確認のあとで削除できる" {
    _groups
    _nav_open
    _key v
    _to "No group"
    _key c
    _see "\"No group\" is not a session"
    _to "Empty" k
    _key r
    _see "\"Empty\" has no conductor: tower group conductor"
    # The hint stays until the next key, over a refresh of the list.
    sleep 2.5
    _see "has no conductor" 1
    _key D
    _see "Remove Group"
    _key n
    _gone "Remove Group"
    [[ "$("$T" group list)" == *Empty* ]]
    _key D
    _see "Remove Group"
    _key y
    _gone "Empty"
    [[ "$("$T" group list)" != *Empty* ]]
    # A group with sessions but no conductor is refused.
    "$T" group conductor "Zebra" --clear 2>/dev/null
    _gone "⚑"
    _to "Zebra"
    _key D
    _see "3 session(s) in this group"
    [[ "$("$T" group list)" == *Zebra* ]]
}

@test "幅が狭くても行は折り返されず、グループ名・指揮者の名前の順に省かれる" {
    _groups
    "$T" group rename Zebra "とても長いグループの名前をここに書いておく" 2>/dev/null
    "$T" rename "指揮者の名前もそれなりに長くしておくことにする" --session "$LEAD" 2>/dev/null
    "$T" rename "子の名前もまた、狭い画面には決して入りきらないほど長い" --session "$KID" 2>/dev/null
    _nav_open 40 30
    _key v
    _see "⚑"
    [[ "$(_screen)" != *"by group"* ]]
    run _screen
    [[ "${lines[3]}" =~ ^"とても長い"[^⚑]*…\ *"⚑ ○ 指揮者の名前".*…$ ]]
    [[ "${lines[4]}" == "  alpha" ]]
    [[ "${lines[5]}" == "    ○ 子の名前もまた"*… ]]
    [[ "${lines[6]}" == "  beta" ]]
    # Wide enough for the name only, then for both.
    nav_tmux resize-window -t "=$TOWER_NAV_SESSION:" -x 50 -y 30
    _see "by group"
}

@test "グループがなければ画面は変わらず、v は作り方を表示する" {
    _nav_open 80 24
    _see "t:tile"
    _see "Done 0" 15
    before=$(_screen)
    _key v
    _see "No groups yet — in a shell: tower group new NAME --conductor SESSION"
    _key g
    _see "t:tile"
    [ "$(_screen | sed 1d)" = "$(sed 1d <<<"$before")" ]
    # With groups, the rows of the project view stay as they were.
    _groups
    _see "v:view"
    diff <(_screen | sed 1d | grep -v 'j/k:nav\|^$') <(sed 1d <<<"$before" | grep -v 'j/k:nav\|^$')
}

@test "行が画面より多くても、カーソルの行とそのグループの見出しは必ず見える" {
    local i id
    _groups
    for i in 1 2 3 4 5 6 7 8 9; do
        id="tower_bbbbbbb$i-0000-4000-8000-00000000000$i"
        _session "$id" "more $i" "$ALPHA"
        "$T" group join Zebra --session "$id" 2>/dev/null
    done
    nav_tmux new-session -d -s "$TOWER_NAV_SESSION" -x 80 -y 12 "$NAV"
    _see "more 1"
    _key v
    _see "by group"
    _key g
    _on "Empty"
    for i in 1 2 3 4 5 6 7 8 9; do
        _to "more $i"
        [[ "$(_screen)" == *"⚑ ○ the lead"* ]]
        [[ "$(_screen)" == *"... +"*" below"* ]]
    done
    _to "loner"
    [[ "$(_screen)" == *"No group"* ]]
    # What is hidden is above, and the row under the tabs has its heading.
    [[ "$(_screen)" == *"... +"*" above"* && "$(_screen)" != *"below"* ]]
    [[ "$(_screen | sed -n 3p)" == "Zebra"* || "$(_screen | sed -n 3p)" == "No group" ]]
    # The header never scrolls off.
    [[ "$(_screen)" == "Sessions"* ]]
    _to "Empty" k
}

@test "指揮者に送っていない知らせの件数が、見出しに表示される" {
    _groups
    _nav_open
    _key v
    _see "⚑"
    CLAUDE_TOWER_NOTICE_MAX=0 "$T" done --session "$KID" --summary x 2>/dev/null
    _see "⚑ ○ the lead [1 notice]"
    CLAUDE_TOWER_NOTICE_MAX=0 "$T" done --session "$KID2" --summary x 2>/dev/null
    _see "⚑ ○ the lead [2 notices]"
}

@test "グループ単位でも、削除と写しの結果が読み直しのあとも残り、タブと検索と f が使える" {
    _groups
    _nav_open
    _key v
    _to "first child"
    _key D
    _see "Confirm?"
    _key y
    _gone "first child"
    sleep 3
    [[ "$(_screen)" != *"first child"* ]]
    [[ "$(_screen)" == *"by group"* ]]
    ! has_metadata "$KID"
    # The conductor's copy is a member, not a second conductor.
    _to "Zebra" k
    _key c
    _see "Copied into the same group"
    [ "$("$T" list --group Zebra | wc -l)" -eq 3 ]
    _see "alpha"
    # / finds a group by name; f reaches a heading; a tab keeps the heading.
    _key / z e b Enter
    _on "Zebra"
    _key f
    _see "jump:"
    _see "aa Empty"
    _key a a
    _on "Empty"
    # Only a running session is in the Done tab.
    session_tmux new-session -d -s "$KID2" -c "$BETA" "sleep 60"
    "$T" done --session "$KID2" --summary x 2>/dev/null
    _see "Done 1" 20
    _key Tab Tab Tab
    _gone "loner"
    _see "second child"
    run _screen
    echo "$output"
    [[ "$output" == *"⚑ ○"*"beta"*"second child"* ]]
    _on "second child"
}
