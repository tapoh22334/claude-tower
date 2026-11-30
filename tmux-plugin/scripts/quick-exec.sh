#!/usr/bin/env bash
# quick-exec.sh - Run one `:` instruction as a non-interactive Claude.
#
# Usage: quick-exec.sh <run dir>     (started by quick_start in lib/quick.sh)
#
# Nobody is there to answer a permission prompt, so the run is fenced in up
# front rather than asked: --permission-mode dontAsk denies every tool call
# that is not pre-approved, --tools offers only Bash and the read-only tools
# (plus Skill, so the tower skill can load), and the only Bash pre-approved
# here is the Tower CLI by its absolute path. Read-only shell commands are
# approved by Claude Code itself. Anything else ends up in
# permission_denials, and that makes the run a failure the Navigator shows.
#
# A denial is not the only way a run falls short: told that writes are
# denied, Claude often declines up front and never calls the tool, so nothing
# is denied and the exit is 0. The reply is therefore structured
# (--json-schema): Claude says whether it did what was asked, and done=false
# is a failure too.
#
# The run's directory receives pid, then finished/exit/output/status (see
# lib/quick.sh). status is written last: its presence means the run is over.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/quick.sh
source "$SCRIPT_DIR/../lib/quick.sh"

dir="${1:?usage: quick-exec.sh <run dir>}"
[[ -d "$dir" ]] || exit 1
printf '%s\n' "$$" >"$dir/pid"

TOWER_SH="$SCRIPT_DIR/tower.sh"
CLAUDE_BIN="${CLAUDE_TOWER_QUICK_CLAUDE:-claude}"

prompt=$(<"$dir/prompt")
IFS=$'\t' read -r row_id row_label row_dir <"$dir/row" || true

# Start where the cursor row lives, so "this project" means that project.
cwd="$HOME"
[[ -n "${row_dir:-}" && -d "$row_dir" ]] && cwd="$row_dir"

if [[ "${row_id:-}" == dir:* ]]; then
    row_desc="Project row. Directory: ${row_dir:-unknown}"
elif [[ -n "${row_id:-}" ]]; then
    row_desc="Session row. Tower session id: ${row_id}. Shown as: ${row_label:-}. Directory: ${row_dir:-unknown}"
else
    row_desc="No row (the list was empty)"
fi

context="You are running one instruction the user typed at the claude-tower Navigator's \`:\` prompt.
You run non-interactively: nobody will read questions or answer prompts, and the user will usually not read your reply unless the run fails. If the instruction is ambiguous, take the most reasonable reading and do it. Set done to false whenever you did not fully carry it out, including when you chose not to try; report says what you did, or why not.

Tower CLI: ${TOWER_SH}
- Call it by that absolute path, one command per Bash call, never through a variable or alias. Only that form is allowed without a prompt.
- You are not inside a Tower pane, so commands that act on \"this session\" need --session <id> (for example: ${TOWER_SH} rename \"<name>\" --session <id>). \`${TOWER_SH} list\` lists the sessions.
- Writing anything other than through the Tower CLI is denied.

The Navigator's cursor was on: ${row_desc}
When the instruction says \"this session\", \"this one\" or \"here\", it means that row."

schema='{"type":"object","properties":{"done":{"type":"boolean","description":"true only if the instruction was fully carried out"},"report":{"type":"string","description":"what was done, or why it could not be done"}},"required":["done","report"]}'

args=(
    -p
    --output-format json
    --json-schema "$schema"
    --permission-mode dontAsk
    --tools "Bash,Read,Grep,Glob,Skill"
    --allowedTools "Bash(${TOWER_SH})" "Bash(${TOWER_SH} *)" Skill Read Grep Glob
    --append-system-prompt "$context"
)

# The Navigator's pane must not leak in: `tower rename` without --session
# would resolve TMUX_PANE to the Navigator's own list pane.
rc=0
(
    cd "$cwd" || exit 1
    unset TMUX TMUX_PANE
    export CLAUDE_TOWER_DIR="${SCRIPT_DIR%/scripts}"
    printf '%s' "$prompt" | "$CLAUDE_BIN" "${args[@]}"
) >"$dir/result.json" 2>"$dir/stderr" || rc=$?

_quick_now
printf '%s\n' "$QUICK_NOW" >"$dir/finished"
printf '%s\n' "$rc" >"$dir/exit"

# ok only when all four agree: exit 0, no error in the result, nothing
# denied, and Claude did not say done=false. Output that is not the expected
# JSON says nothing about success, so it counts as a failure too.
status=failed
output=""
if command -v jq >/dev/null 2>&1 &&
    summary=$(jq -r '
        [(.is_error // false), ((.permission_denials // []) | length),
         (if .structured_output.done == false then "no" else "yes" end)] | @tsv
    ' "$dir/result.json" 2>/dev/null) && [[ -n "$summary" ]]; then
    IFS=$'\t' read -r is_error denied did_all <<<"$summary"
    output=$(jq -r '
        (.structured_output.report // .result // "") +
        (if ((.permission_denials // []) | length) > 0 then
            "\n\nDenied:\n" + ((.permission_denials) | map("- " + .tool_name + ": " +
                ((.tool_input.command // .tool_input.file_path // (.tool_input | tostring)) | tostring)) | join("\n"))
         else "" end)
    ' "$dir/result.json" 2>/dev/null) || output=""
    if [[ $rc -eq 0 && "$is_error" == false && "$denied" == 0 && "$did_all" == yes ]]; then
        status=ok
    fi
else
    output=$(cat "$dir/result.json" 2>/dev/null)
fi
if [[ $rc -ne 0 ]]; then
    output+=$'\n\n'"exit code $rc"
    [[ -s "$dir/stderr" ]] && output+=$'\n'"$(tail -n 20 "$dir/stderr")"
fi
printf '%s\n' "$output" >"$dir/output"
printf '%s\n' "$status" >"$dir/status"
exit 0
