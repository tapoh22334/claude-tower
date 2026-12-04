#!/usr/bin/env bash
# trust-watch.sh SESSION DIR - answer Claude's folder-trust dialog after a
# launch (#194); see watch_trust_dialog in lib/trust-dialog.sh.
#
# A process of its own, started with exec by start_claude_session: a
# backgrounded subshell would inherit the descriptors bash saves while a
# redirection such as `start_claude_session ... >&2` is in force, among them
# the write end of a caller's $(...) pipe, and `tower open` would then wait
# for the watcher's whole 30 seconds before printing the id.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOWER_SCRIPT_NAME="trust-watch.sh"
source "$SCRIPT_DIR/../lib/common.sh"
set +e
trap '' HUP

watch_trust_dialog "$1" "$2"
