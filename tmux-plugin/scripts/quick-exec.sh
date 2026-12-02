#!/usr/bin/env bash
# quick-exec.sh - Old name of quick-cmd-exec.sh (#147).
#
# A Navigator list loop started before the upgrade keeps its functions in
# memory and still starts runs by this path. Without this file its `:` would
# do nothing until the Navigator is restarted. exec keeps the pid the run
# directory records. Until that Navigator restarts, ↑/↓ in its prompt does
# not show past results in the right pane (it writes the old quick_view
# state file, the new view reads quick_cmd_view). Remove once no Navigator from before #147 can be left.
exec "${BASH_SOURCE[0]%/*}/quick-cmd-exec.sh" "$@"
