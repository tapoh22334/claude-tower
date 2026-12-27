#!/usr/bin/env bash
# navigator-list.sh - Left pane: Session list with vim-style navigation
#
# This script runs in the left pane of Navigator.
# It displays the session list and handles navigation keys.
# When switching sessions, it updates the state file and signals the right pane.
#
# The implementation lives in ../lib/nav/, one file per responsibility; this
# file is only the entry point that wires them together in dependency order.

# Use pipefail but handle errors gracefully instead of exiting
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Identify which Navigator pane this loop is running in, before common.sh is
# sourced — the state accessors there consult it to decide whether this
# process is still the live list pane or one that outlived its Navigator.
# Empty outside tmux (running the script directly), which leaves the
# ownership check inert and the old unguarded behaviour in place.
TOWER_NAV_PANE="${TMUX_PANE:-}"
export TOWER_NAV_PANE
# A person is at these keys, whatever started the Navigator: a prompt sent
# from here is theirs (#242). session_tmux keeps this out of the sessions.
export CLAUDE_TOWER_SENDER=owner
unset CLAUDE_TOWER_SESSION_ID

source "$SCRIPT_DIR/../lib/common.sh"

# Error handler - log and continue instead of exiting
handle_script_error() {
    local line="$1" file="${2:-navigator-list.sh}"
    # The Navigator is spread over lib/nav/*.sh now; $LINENO counts within
    # the file being sourced, so name that file rather than this one.
    error_log "${file##*/}: Error at line $line"
    # Don't exit - the main loop will continue
}

trap 'handle_script_error $LINENO "${BASH_SOURCE[0]:-}"' ERR

# shellcheck source=../lib/nav/nav-render.sh
source "$SCRIPT_DIR/../lib/nav/nav-render.sh"
# shellcheck source=../lib/nav/nav-tabs.sh
source "$SCRIPT_DIR/../lib/nav/nav-tabs.sh"
# shellcheck source=../lib/nav/nav-build.sh
source "$SCRIPT_DIR/../lib/nav/nav-build.sh"
# shellcheck source=../lib/nav/nav-cache.sh
source "$SCRIPT_DIR/../lib/nav/nav-cache.sh"
# shellcheck source=../lib/nav/nav-groups.sh
source "$SCRIPT_DIR/../lib/nav/nav-groups.sh"
# shellcheck source=../lib/nav/nav-view-signal.sh
source "$SCRIPT_DIR/../lib/nav/nav-view-signal.sh"
# shellcheck source=../lib/nav/nav-optimistic.sh
source "$SCRIPT_DIR/../lib/nav/nav-optimistic.sh"
# shellcheck source=../lib/nav/nav-actions.sh
source "$SCRIPT_DIR/../lib/nav/nav-actions.sh"
# shellcheck source=../lib/nav/nav-start.sh
source "$SCRIPT_DIR/../lib/nav/nav-start.sh"
# shellcheck source=../lib/nav/nav-search.sh
source "$SCRIPT_DIR/../lib/nav/nav-search.sh"
# shellcheck source=../lib/nav/nav-jump.sh
source "$SCRIPT_DIR/../lib/nav/nav-jump.sh"
# shellcheck source=../lib/nav/nav-profile.sh
source "$SCRIPT_DIR/../lib/nav/nav-profile.sh"
source "$SCRIPT_DIR/../lib/nav/nav-quick-cmd.sh"
# shellcheck source=../lib/nav/nav-newprompt.sh
source "$SCRIPT_DIR/../lib/nav/nav-newprompt.sh"
# shellcheck source=../lib/nav/nav-loop.sh
source "$SCRIPT_DIR/../lib/nav/nav-loop.sh"

# Only start the render loop when executed directly, so tests can source
# this file to reach its functions.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main_loop
fi
