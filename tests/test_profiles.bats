#!/usr/bin/env bats
# Unit tests for session profiles (value/012-provider-profiles):
# definition parsing, validation, the default, and the profile CLI.

load 'test_helper'

setup() {
    source_common
    setup_test_env
}

teardown() {
    teardown_test_env
}

write_profile() {
    local name="$1"
    shift
    mkdir -p "$CLAUDE_TOWER_PROFILE_DIR"
    printf '%s\n' "$@" >"$CLAUDE_TOWER_PROFILE_DIR/$name.env"
}

@test "profile_load: claude is always usable and sets nothing" {
    profile_load claude
    [ "${#PROFILE_VARS_NAMES[@]}" -eq 0 ]
    [ "${#PROFILE_VARS_VALUES[@]}" -eq 0 ]
}

@test "profile_load: a missing definition fails and names the file" {
    local rc=0
    profile_load nope || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *"$CLAUDE_TOWER_PROFILE_DIR/nope.env"* ]]
}

@test "profile_load: KEY=VALUE lines become variables" {
    write_profile deepseek 'FOO=bar' 'ANTHROPIC_MODEL=deepseek-chat'
    profile_load deepseek
    [ "${PROFILE_VARS_NAMES[0]}" = FOO ]
    [ "${PROFILE_VARS_VALUES[0]}" = bar ]
    [ "${PROFILE_VARS_NAMES[1]}" = ANTHROPIC_MODEL ]
    [ "${PROFILE_VARS_VALUES[1]}" = deepseek-chat ]
}

@test "profile_load: @file: values are read and trimmed" {
    local key="$BATS_TEST_TMPDIR/key"
    printf '  marker-secret-value  \n' >"$key"
    write_profile deepseek "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_load deepseek
    [ "${PROFILE_VARS_VALUES[0]}" = marker-secret-value ]
}

@test "profile_load: an empty value is dropped, not an error" {
    write_profile deepseek 'FOO=bar' 'EMPTY='
    profile_load deepseek
    [ "$?" -eq 0 ]
    [ "${#PROFILE_VARS_NAMES[@]}" -eq 1 ]
    [ "${PROFILE_VARS_NAMES[0]}" = FOO ]
}

@test "profile_load: a secret written directly is refused, and the value never appears" {
    write_profile deepseek 'ANTHROPIC_AUTH_TOKEN=sk-do-not-leak-this'
    local rc=0
    profile_load deepseek || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *ANTHROPIC_AUTH_TOKEN* ]]
    [[ "$PROFILE_ERR" != *sk-do-not-leak-this* ]]
}

@test "profile_load: a secret suffix accepts an @file value" {
    local key="$BATS_TEST_TMPDIR/key"
    printf 'marker\n' >"$key"
    write_profile deepseek \
        'ANTHROPIC_BASE_URL=https://api.example.com/anthropic' \
        "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_load deepseek
    [ "$?" -eq 0 ]
}

@test "profile_load: an unreadable or empty @file fails" {
    write_profile deepseek "ANTHROPIC_AUTH_TOKEN=@file:$BATS_TEST_TMPDIR/missing"
    local rc=0
    profile_load deepseek || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *ANTHROPIC_AUTH_TOKEN* ]]

    : >"$BATS_TEST_TMPDIR/empty"
    write_profile deepseek "ANTHROPIC_AUTH_TOKEN=@file:$BATS_TEST_TMPDIR/empty"
    rc=0
    profile_load deepseek || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *ANTHROPIC_AUTH_TOKEN* ]]
}

@test "profile_load: an invalid variable name fails" {
    write_profile deepseek 'NOT A VAR=value'
    local rc=0
    profile_load deepseek || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *"line 1 "*"variable name"* ]]
}

@test "profile_load: ANTHROPIC_BASE_URL without auth fails; with auth passes" {
    write_profile deepseek 'ANTHROPIC_BASE_URL=https://api.example.com/anthropic'
    local rc=0
    profile_load deepseek || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$PROFILE_ERR" == *ANTHROPIC_BASE_URL* ]]

    local key="$BATS_TEST_TMPDIR/token"
    printf 'tok\n' >"$key"
    write_profile deepseek \
        'ANTHROPIC_BASE_URL=https://api.example.com/anthropic' \
        "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_load deepseek
    [ "$?" -eq 0 ]
}

@test "profile_load: a definition with no model is accepted" {
    local key="$BATS_TEST_TMPDIR/token"
    printf 'tok\n' >"$key"
    write_profile deepseek \
        'ANTHROPIC_BASE_URL=https://api.example.com/anthropic' \
        "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_load deepseek
    [ "$?" -eq 0 ]
}

@test "profile_default: claude when unset; write and read back" {
    [ "$(profile_default)" = claude ]
    write_profile deepseek 'ANTHROPIC_MODEL=x'
    profile_default_write deepseek
    [ "$(profile_default)" = deepseek ]
}

@test "profile_resolve_new: explicit wins over group and global" {
    write_profile a 'ANTHROPIC_MODEL=a'
    write_profile b 'ANTHROPIC_MODEL=b'
    write_profile c 'ANTHROPIC_MODEL=c'
    profile_default_write c
    profile_group_default_write g1 b
    [ "$(profile_resolve_new a g1 0)" = a ]
    [ "$(profile_resolve_new '' g1 0)" = b ]
    [ "$(profile_resolve_new '' g1 1)" = c ] # a conductor skips the group default
    [ "$(profile_resolve_new '' '' 0)" = c ]
}

@test "profile_save: records a name, claude clears it, delete_metadata clears it" {
    local sid=tower_11111111-1111-4111-8111-111111111111
    profile_save "$sid" deepseek
    profile_of_set "$sid"
    [ "$?" -eq 0 ]
    [ "$PROFILE_OF" = deepseek ]
    profile_save "$sid" claude
    run profile_of_set "$sid"
    [ "$status" -eq 1 ]
    profile_save "$sid" deepseek
    save_metadata "$sid"
    delete_metadata "$sid"
    [ ! -e "$CLAUDE_TOWER_METADATA_DIR/$sid.profile" ]
}

@test "profile_launch_cmd: claude is byte-for-byte the same command" {
    [ "$(profile_launch_cmd claude 'claude --session-id abc')" = 'claude --session-id abc' ]
}

@test "profile_launch_cmd: a profile wraps the command through profile-exec.sh" {
    local out
    out=$(profile_launch_cmd deepseek 'claude --session-id abc')
    [[ "$out" == *profile-exec.sh* ]]
    [[ "$out" == *" deepseek claude --session-id abc" ]]
}

@test "profile list: includes claude, marks the default, and hides key values" {
    local key="$BATS_TEST_TMPDIR/key"
    printf 'secret-marker-12345\n' >"$key"
    write_profile deepseek \
        'ANTHROPIC_BASE_URL=https://api.example.com/anthropic' \
        'ANTHROPIC_MODEL=deepseek-chat' \
        "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_default_write deepseek

    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" list
    [ "$status" -eq 0 ]
    [[ "$output" == *$'claude\t\t\t\t'* ]]
    [[ "$output" == *$'deepseek\t*\thttps://api.example.com/anthropic\tdeepseek-chat\t'* ]]
    [[ "$output" != *secret-marker-12345* ]]
}

@test "profile list --json: same facts as an array, no key values" {
    local key="$BATS_TEST_TMPDIR/key"
    printf 'secret-marker-12345\n' >"$key"
    write_profile deepseek \
        'ANTHROPIC_BASE_URL=https://api.example.com/anthropic' \
        'ANTHROPIC_MODEL=deepseek-chat' \
        "ANTHROPIC_AUTH_TOKEN=@file:$key"
    profile_default_write deepseek

    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" list --json
    [ "$status" -eq 0 ]
    [[ "$output" == *'"name":"deepseek"'* ]]
    [[ "$output" == *'"default":true'* ]]
    [[ "$output" == *'"endpoint":"https://api.example.com/anthropic"'* ]]
    [[ "$output" == *'"model":"deepseek-chat"'* ]]
    [[ "$output" == *'"usable":true'* ]]
    [[ "$output" != *secret-marker-12345* ]]
}

@test "profile list: an unusable definition shows its reason, not its value" {
    write_profile broken 'ANTHROPIC_AUTH_TOKEN=sk-broken-secret'
    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" list
    [ "$status" -eq 0 ]
    [[ "$output" == *'broken'* ]]
    [[ "$output" == *'@file:<path>'* ]]
    [[ "$output" != *sk-broken-secret* ]]
}

@test "profile default: prints the current default without a name" {
    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" default
    [ "$status" -eq 0 ]
    [ "$output" = claude ]
    write_profile deepseek 'ANTHROPIC_MODEL=x'
    profile_default_write deepseek
    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" default
    [ "$output" = deepseek ]
}

@test "profile default: refuses an unusable profile" {
    write_profile broken 'ANTHROPIC_AUTH_TOKEN=sk-direct'
    run "$PROJECT_ROOT/tmux-plugin/scripts/profile.sh" default broken
    [ "$status" -eq 1 ]
    [[ "$output" == *broken* ]]
}

@test "tower list --json: each session carries its profile, claude by name" {
    export CLAUDE_LIVE_SESSIONS_DIR="$BATS_TEST_TMPDIR/live"
    mkdir -p "$CLAUDE_LIVE_SESSIONS_DIR"
    local sid=tower_11111111-1111-4111-8111-111111111111
    create_mock_metadata "$sid" "a session"
    printf 'deepseek\n' >"$CLAUDE_TOWER_METADATA_DIR/$sid.profile"

    run "$PROJECT_ROOT/tmux-plugin/scripts/session-list.sh" --json --id "$sid"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"profile":"deepseek"'* ]]

    rm -f "$CLAUDE_TOWER_METADATA_DIR/$sid.profile"
    run "$PROJECT_ROOT/tmux-plugin/scripts/session-list.sh" --json --id "$sid"
    [[ "$output" == *'"profile":"claude"'* ]]
}

@test "profile_names_set: claude first, then the .env files by name" {
    write_profile zeta 'ANTHROPIC_MODEL=z'
    write_profile alpha 'ANTHROPIC_MODEL=a'
    write_profile mid 'ANTHROPIC_MODEL=m'
    profile_names_set
    [ "${PROFILE_NAMES[*]}" = "claude alpha mid zeta" ]
}

@test "tower group profile: sets, clears, and is removed with the group" {
    write_profile deepseek 'ANTHROPIC_MODEL=deepseek-chat'
    local gid
    gid=$(TOWER_QUIET_ERRORS=1 "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group new deepgroup 2>/dev/null)
    [[ "$gid" =~ ^g_[0-9a-f]{8}$ ]]

    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group profile "$gid" deepseek
    [ "$status" -eq 0 ]
    [ "$output" = "$gid" ]
    [ "$(cat "$CLAUDE_TOWER_PROFILE_DIR/group-$gid")" = deepseek ]
    # The group's default feeds a new session, but not a conductor's.
    [ "$(profile_resolve_new '' "$gid" 0)" = deepseek ]
    [ "$(profile_resolve_new '' "$gid" 1)" = claude ]

    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group profile "$gid" --clear
    [ "$status" -eq 0 ]
    [ ! -e "$CLAUDE_TOWER_PROFILE_DIR/group-$gid" ]
    [ "$(profile_resolve_new '' "$gid" 0)" = claude ]

    "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group profile "$gid" deepseek
    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group rm "$gid" --force
    [ "$status" -eq 0 ]
    [ ! -e "$CLAUDE_TOWER_PROFILE_DIR/group-$gid" ]
}

@test "tower group profile: refuses an unusable profile" {
    write_profile broken 'ANTHROPIC_AUTH_TOKEN=sk-direct'
    local gid
    gid=$(TOWER_QUIET_ERRORS=1 "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group new deepgroup2 2>/dev/null)
    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" group profile "$gid" broken
    [ "$status" -eq 1 ]
    [[ "$output" == *broken* ]]
}

@test "help, README and the tower skill say how to write and use profiles" {
    run "$PROJECT_ROOT/tmux-plugin/scripts/tower.sh" help
    [ "$status" -eq 0 ]
    [[ "$output" == *"profile"*"KEY=VALUE"* ]]
    [[ "$output" == *"@file:"* ]]
    grep -q 'tower profile list' "$PROJECT_ROOT/README.md"
    grep -q 'KEY=VALUE' "$PROJECT_ROOT/README.md"
    grep -q '@file:' "$PROJECT_ROOT/README.md"
    grep -q 'tower profile' "$PROJECT_ROOT/skills/tower/SKILL.md"
    grep -q 'KEY=VALUE' "$PROJECT_ROOT/skills/tower/SKILL.md"
}
