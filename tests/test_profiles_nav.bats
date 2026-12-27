#!/usr/bin/env bats
# Navigator profile keys (value/012-provider-profiles): the picker footer and
# Ctrl-P's candidate cycling. The read loop itself needs a terminal, so it is
# exercised by the integration tests; these cover the pure parts.

load 'test_helper'

NAV="$PROJECT_ROOT/tmux-plugin/scripts/navigator-list.sh"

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

@test "Ctrl-P cycles the new-session profile through every candidate and wraps" {
    source "$NAV" 2>/dev/null || true
    write_profile alpha 'ANTHROPIC_MODEL=a'
    write_profile zeta 'ANTHROPIC_MODEL=z'
    NAV_NEWP_PROFILE=claude
    _profile_cycle_new
    [ "$NAV_NEWP_PROFILE" = alpha ]
    _profile_cycle_new
    [ "$NAV_NEWP_PROFILE" = zeta ]
    _profile_cycle_new
    [ "$NAV_NEWP_PROFILE" = claude ]
}

@test "Ctrl-P with only claude stays on claude" {
    source "$NAV" 2>/dev/null || true
    NAV_NEWP_PROFILE=claude
    _profile_cycle_new
    [ "$NAV_NEWP_PROFILE" = claude ]
}

@test "the move picker numbers candidates, marks the current one and unusable ones" {
    source "$NAV" 2>/dev/null || true
    write_profile deepseek 'ANTHROPIC_MODEL=d'
    write_profile broken 'ANTHROPIC_API_KEY=sk-direct'
    NAV_PROFILE_PICK=move
    NAV_PROFILE_PICK_NAMES=(claude deepseek broken)
    NAV_PROFILE_PICK_OK=(1 1 0)
    NAV_PROFILE_PICK_MARK=deepseek
    _profile_pick_footer
    [ "$NAV_PROFILE_FOOTER" = "Move this session to:  1 claude  2 deepseek*  3 broken✗  Esc:cancel" ]
}

@test "the default picker numbers candidates and marks the current default" {
    source "$NAV" 2>/dev/null || true
    write_profile deepseek 'ANTHROPIC_MODEL=d'
    NAV_PROFILE_PICK=default
    NAV_PROFILE_PICK_NAMES=(claude deepseek)
    NAV_PROFILE_PICK_OK=(1 1)
    NAV_PROFILE_PICK_MARK=claude
    _profile_pick_footer
    [ "$NAV_PROFILE_FOOTER" = "New sessions use:  1 claude*  2 deepseek  Esc:cancel" ]
}
