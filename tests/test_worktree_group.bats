#!/usr/bin/env bats
# A session in a git worktree is listed under its repository's project (#154):
# the worktree path is replaced by the main working tree's before the group is
# decided, the registry never gains a worktree path, and a registered project
# whose directory is gone says so on its header row.

load 'test_helper'

setup() {
    source_common
    setup_test_env
    W="$BATS_TEST_TMPDIR/ws"
    mkdir -p "$W/repo/sub"
    git -C "$W/repo" init -q
    git -C "$W/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
    git -C "$W/repo" worktree add -q "$W/repo-feature" 2>/dev/null
    mkdir -p "$W/repo-feature/sub" "$W/plain"
    REPO=$(cd "$W/repo" && pwd -P)
    WT=$(cd "$W/repo-feature" && pwd -P)
    PLAIN=$(cd "$W/plain" && pwd -P)
}

teardown() {
    teardown_test_env
}

_nav() {
    # shellcheck disable=SC1090
    source "$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh" 2>/dev/null || true
}

_stub_build() {
    mark_session_seen() { :; }
    init_session_seen() { :; }
    is_session_unread() { return 1; }
    count_unregistered_processes_in_dir() { echo 0; }
    list_live_claude_processes() { :; }
    build_live_id_map() { :; }
    _session_label() { echo "x"; }
}

# --- project_root_dir --------------------------------------------------------

@test "root: a linked worktree resolves to the main working tree" {
    [ "$(project_root_dir "$WT")" = "$REPO" ]
}

@test "root: a subdirectory of a worktree keeps its place under the main tree" {
    [ "$(project_root_dir "$WT/sub")" = "$REPO/sub" ]
}

@test "root: the main tree, a plain dir and a missing dir stay as they are" {
    [ "$(project_root_dir "$REPO")" = "$REPO" ]
    [ "$(project_root_dir "$REPO/sub")" = "$REPO/sub" ]
    [ "$(project_root_dir "$PLAIN")" = "$PLAIN" ]
    [ "$(project_root_dir "$W/nowhere")" = "$W/nowhere" ]
}

@test "root: the answer is cached per directory, so git runs once" {
    local log="$BATS_TEST_TMPDIR/git.log"
    git() { echo x >>"$log"; command git "$@"; }
    project_root_dir "$WT" >/dev/null
    project_root_dir "$WT" >/dev/null
    project_root_dir "$PLAIN" >/dev/null
    project_root_dir "$PLAIN" >/dev/null
    [ "$(wc -l <"$log")" -eq 2 ]
}

@test "root: a worktree seen before it was removed still resolves to the main tree" {
    project_root_dir "$WT" >/dev/null
    git -C "$REPO" worktree remove --force "$WT"
    [ ! -d "$WT" ]
    [ "$(project_root_dir "$WT")" = "$REPO" ]
}

# --- registry ----------------------------------------------------------------

@test "registry: registering a worktree stores the main tree" {
    register_project "$WT"
    [ "$(list_projects)" = "$REPO" ]
    register_project "$REPO"
    [ "$(wc -l <"$TOWER_PROJECTS_FILE")" -eq 1 ]
}

@test "registry: unregistering the main tree also drops an old worktree line" {
    printf '%s\n%s\n' "$REPO" "$WT" >"$TOWER_PROJECTS_FILE"
    unregister_project "$REPO"
    [ -z "$(list_projects)" ]
}

@test "registry: session_project_dir folds a worktree launch dir, session_cwd_dir does not" {
    save_metadata "tower_11111111-0000-4000-8000-000000000001" "" "$WT"
    [ "$(session_project_dir tower_11111111-0000-4000-8000-000000000001)" = "$REPO" ]
    [ "$(session_cwd_dir tower_11111111-0000-4000-8000-000000000001)" = "$WT" ]
    [ "$(project_session_count "$REPO")" -eq 1 ]
}

# --- the built list ------------------------------------------------------------

@test "build: a worktree session sits under the main project with the worktree mark" {
    _nav
    _stub_build
    register_project "$REPO"
    list_all_sessions() { printf '%s\n' "tower_a:active" "tower_b:active"; }
    _session_cwd() {
        case "$1" in
            tower_a) echo "$REPO" ;;
            tower_b) echo "$WT" ;;
        esac
    }
    build_session_list
    [ "${#SESSION_IDS[@]}" -eq 3 ]
    [ "${SESSION_IDS[0]}" = "dir:$REPO" ]
    [ "${SESSION_IDS[1]}" = "tower_a" ]
    [ "${SESSION_IDS[2]}" = "tower_b" ]
    [ "${SESSION_DIRS[2]}" = "$REPO" ]
    [[ "${SESSION_DISPLAYS[1]}" != *"$ICON_GIT"* ]]
    [[ "${SESSION_DISPLAYS[2]}" == *"$ICON_GIT"* ]]
}

@test "build: a worktree path already in the registry is shown as the main project" {
    _nav
    _stub_build
    printf '%s\n%s\n' "$REPO" "$WT" >"$TOWER_PROJECTS_FILE"
    list_all_sessions() { :; }
    build_session_list
    [ "${#SESSION_IDS[@]}" -eq 1 ]
    [ "${SESSION_IDS[0]}" = "dir:$REPO" ]
}

@test "build: a registered project whose directory is gone carries the ✗ mark" {
    _nav
    _stub_build
    printf '%s\n%s\n' "$PLAIN" "$W/gone" >"$TOWER_PROJECTS_FILE"
    list_all_sessions() { :; }
    build_session_list
    [ "${#SESSION_IDS[@]}" -eq 2 ]
    [ "${SESSION_IDS[0]}" = "dir:$W/gone" ]
    [[ "${SESSION_DISPLAYS[0]}" == *"gone"*"$ICON_STATE_DEAD"* ]]
    [[ "${SESSION_DISPLAYS[1]}" != *"$ICON_STATE_DEAD"* ]]
}

@test "add: a worktree row offers the worktree, not the main tree, as the default dir" {
    _nav
    get_nav_selected() { echo "tower_b"; }
    _session_cwd() { echo "$WT"; }
    [ "$(_add_default_dir)" = "$WT" ]
}

@test "root: a .git file that is not a worktree (separate git dir, submodule) runs git once" {
    git init -q --separate-git-dir "$W/sep.git" "$W/sepwork"
    [ -f "$W/sepwork/.git" ]
    local log="$BATS_TEST_TMPDIR/git.log" sep
    sep=$(cd "$W/sepwork" && pwd -P)
    git() { echo x >>"$log"; command git "$@"; }
    [ "$(project_root_dir "$sep")" = "$sep" ]
    [ "$(project_root_dir "$sep")" = "$sep" ]
    [ "$(project_root_dir "$sep")" = "$sep" ]
    [ "$(wc -l <"$log")" -eq 1 ]
    [ "$(grep -c "^$sep"$'\t' "$TOWER_WORKTREE_ROOTS_FILE")" -eq 1 ]
}

@test "root: a subdirectory only the worktree has goes to the main tree's top" {
    mkdir -p "$WT/newpkg"
    [ "$(project_root_dir "$WT/newpkg")" = "$REPO" ]
}

@test "root: a plain dir made where a worktree used to be is no longer folded" {
    project_root_dir "$WT" >/dev/null
    git -C "$REPO" worktree remove --force "$WT"
    mkdir -p "$WT"
    [ "$(project_root_dir "$WT")" = "$WT" ]
}

@test "project add: a worktree path registers the main project and reports it" {
    run --separate-stderr "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" project add "$WT"
    [ "$status" -eq 0 ]
    [ "$output" = "$REPO" ]
    [ "$(list_projects)" = "$REPO" ]
}

@test "project rm: a worktree path removes the main project and reports it" {
    register_project "$REPO"
    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" project rm "$WT"
    [ "$status" -eq 0 ]
    [ "${lines[${#lines[@]}-1]}" = "$REPO" ]
    [ -z "$(list_projects)" ]
}
