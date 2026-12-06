#!/usr/bin/env bash
# ask-exec.sh - Answer one `tower ask` question with a throwaway Claude.
#
# Usage: ask-exec.sh <run dir>     (started by scripts/ask.sh, detached)
#
# Nobody is there to approve anything, and the asker may use this without
# asking the owner (#208), so the run is fenced to reading up front:
# --permission-mode dontAsk refuses every tool call that is not
# pre-approved, --tools offers only Bash and the read-only tools, and only
# Read/Grep/Glob are pre-approved. Claude Code itself approves the shell
# commands it judges read-only; any other call is refused, never asked.
# --no-session-persistence keeps the Claude transcript off disk, so nothing
# of the run outlives it but the question and answer this script writes.
#
# The fence must not depend on the directory asked about. dontAsk counts the
# allow rules of every settings file as pre-approval, and a project's
# .claude/settings.local.json allowed `Bash(touch:*)` and `gh pr merge`: an
# ask there wrote a file (checked with the real claude, #208). Its hooks ran
# too (a SessionStart hook, claude-flow's daemon start). So no settings file
# is loaded (--setting-sources with none), hooks are off, and no MCP server
# is started. Authentication is not a setting (OAuth is read either way);
# --bare would skip OAuth, which is why it is not used.
#
# The stream (--output-format stream-json) is kept while the run goes, so a
# run stopped at its time limit still hands back what Claude had written.
# It is removed once the answer is out.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/ask.sh
source "$SCRIPT_DIR/../lib/ask.sh"

run="${1:?usage: ask-exec.sh <run dir>}"
[[ -d "$run" ]] || exit 1
printf '%s\n' "$$" >"$run/pid"

CLAUDE_BIN="${CLAUDE_TOWER_ASK_CLAUDE:-claude}"
# Seconds between TERM and KILL when the time limit is reached.
GRACE="${CLAUDE_TOWER_ASK_GRACE:-5}"

cwd=""
limit=""
_ask_read "$run/dir" && cwd="$ASK_LINE"
_ask_read "$run/timeout" && limit="$ASK_LINE"
[[ "$limit" =~ ^[0-9]+$ ]] || limit=$ASK_TIMEOUT_DEFAULT

context="You are answering one question put to you through claude-tower's \`ask\`, usually by another Claude session working elsewhere.
- You run non-interactively. Nobody will answer questions or approve prompts.
- Only reading is allowed: Read, Grep, Glob and read-only shell commands. Anything that writes or needs approval is refused, so do not try to edit files, run builds or tests, or commit.
- The asker does not share your context. Make the answer self-contained and concise, and cite file paths (with line numbers where it helps).
- If reading cannot settle something, say what is unknown instead of guessing.
- You have about ${limit} seconds; answer once you know enough rather than exploring everything.
Project directory: ${cwd}"

args=(
    -p
    --output-format stream-json
    --verbose
    --no-session-persistence
    --permission-mode dontAsk
    --tools "Bash,Read,Grep,Glob"
    --allowedTools Read Grep Glob
    --setting-sources ""
    --settings '{"disableAllHooks":true}'
    --strict-mcp-config
    --append-system-prompt "$context"
)

rc=0
if [[ -n "$cwd" && -d "$cwd" ]]; then
    # Job control puts claude in a process group of its own (pgid = its
    # pid), so the time limit stops the commands it runs too, not just
    # claude: a `find /` left running would outlive the run.
    set -m
    (
        cd "$cwd" || exit 1
        # The asker is often a Claude session: its own session variables
        # would make this claude take itself for that session's SDK child
        # (#165). TMUX would point Tower commands at the asker's pane.
        for v in "${!CLAUDE_CODE_@}"; do unset "$v"; done
        unset CLAUDECODE CLAUDE_PID CLAUDE_EFFORT TMUX TMUX_PANE
        # Tower's own control variables (TOWER_START_DETACH, ...) are the
        # asker's, not this run's.
        for v in "${!TOWER_@}"; do unset "$v"; done
        exec "$CLAUDE_BIN" "${args[@]}" <"$run/question"
    ) >"$run/stream.jsonl" 2>"$run/stderr" &
    cpid=$!
    # The watchdog checks once a second, so it ends within a second of
    # claude and leaves nothing behind.
    (
        end=$((SECONDS + limit))
        while kill -0 "$cpid" 2>/dev/null; do
            if ((SECONDS >= end)); then
                : >"$run/timed_out"
                kill -TERM -- "-$cpid" 2>/dev/null
                for ((i = 0; i < GRACE; i++)); do
                    kill -0 "$cpid" 2>/dev/null || exit 0
                    sleep 1
                done
                kill -KILL -- "-$cpid" 2>/dev/null
                exit 0
            fi
            sleep 1
        done
    ) &
    wpid=$!
    wait "$cpid" || rc=$?
    wait "$wpid" 2>/dev/null
    set +m
    # Whatever claude left in its group is gone with the run.
    kill -KILL -- "-$cpid" 2>/dev/null
else
    printf 'No such directory: %s\n' "$cwd" >"$run/stderr"
    rc=1
fi

printf '%s\n' "$(date +%s)" >"$run/finished"
printf '%s\n' "$rc" >"$run/exit"

# Lines that are not JSON (a crash message on stdout) are skipped, not fatal.
have_jq=0
command -v jq >/dev/null 2>&1 && have_jq=1
_stream() {
    jq -rR "fromjson? | $1" "$run/stream.jsonl" 2>/dev/null
}

result_seen=0
is_error=true
result_text=""
partial=""
denied=""
if ((have_jq)) && [[ -s "$run/stream.jsonl" ]]; then
    # A file, not $(...)|grep: a match test on a pipe can fail at random
    # under pipefail.
    [[ -n "$(_stream 'select(.type == "result") | .type')" ]] && result_seen=1
    is_error=$(_stream 'select(.type == "result") | (.is_error // false) | tostring' | tail -n 1)
    result_text=$(_stream 'select(.type == "result") | (.result // "")')
    partial=$(_stream 'select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text')
    denied=$(_stream 'select(.type == "result") | (.permission_denials // [])[] |
        .tool_name + ": " + ((.tool_input.command // .tool_input.file_path // (.tool_input | tostring)) | tostring)')
fi

status=failed
answer=""
# An answer that came in as the limit struck is still the answer.
if ((result_seen)) && [[ "$is_error" == false ]] && [[ $rc -eq 0 || -f "$run/timed_out" ]]; then
    status=ok
    answer="$result_text"
    [[ -n "$answer" ]] || answer="$partial"
elif [[ -f "$run/timed_out" ]]; then
    status=timeout
    answer="$partial"
    [[ -n "$answer" ]] || answer="(no answer before the ${limit}s time limit)"
else
    answer="${result_text:-$partial}"
    [[ -n "$answer" ]] && answer+=$'\n\n'
    if ((! have_jq)); then
        answer+="jq is not installed; the answer could not be read."
    else
        answer+="claude failed (exit code $rc)"
    fi
    [[ -s "$run/stderr" ]] && answer+=$'\n'"$(tail -n 20 "$run/stderr")"
fi

printf '%s\n' "$answer" >"$run/answer"
[[ -n "$denied" ]] && printf '%s\n' "$denied" >"$run/denied"
rm -f "$run/stream.jsonl" "$run/stderr" "$run/timed_out"
printf '%s\n' "$status" >"$run/status"
exit 0
