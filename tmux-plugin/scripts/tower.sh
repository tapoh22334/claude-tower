#!/usr/bin/env bash
# tower.sh - Main entry point for claude-tower
# A parallel Claude Code orchestrator
#
# Usage: tower.sh [command] [args...]
#
# Commands:
#   (none)      Launch Navigator UI
#   list        List all sessions
#   add         Add or create a session
#   capture     Print the end of a running session's screen
#   send        Type a message (or /skill) into a running session
#   rename      Set or clear a session's Navigator display name
#   done        Mark a session done with a summary (or show / clear it)
#   stop        End a done session's processes, keeping it listed
#   open        Start a new session in a directory (optional initial prompt)
#   ask         Put one question to a throwaway Claude in a directory
#   group       Group sessions and name each group's conductor
#   profile     List, set and switch session profiles (provider env vars)
#   project new Create a project directory, git init, start its first session
#   project add Put a directory on the Navigator list (no session)
#   project rm  Remove a project from the Navigator list
#   project list  Directories a session can be started in by name
#   delete      Delete session
#   restore     Restore dormant session(s)
#   tile        Launch Tile mode
#   help        Show help
#
# Environment:
#   CLAUDE_TOWER_PROGRAM      Program to run (default: claude)
#   CLAUDE_TOWER_METADATA_DIR Metadata directory
#   CLAUDE_TOWER_DEBUG        Enable debug logging (1)

set -euo pipefail

# `make install` puts a symlink to this file on PATH (~/.local/bin/tower), so
# follow links to the real file before looking for ../lib and the sibling
# scripts; dirname of the link would be ~/.local/bin.
_tower_src="${BASH_SOURCE[0]}"
while [[ -L "$_tower_src" ]]; do
    _tower_dir="$(cd -P "$(dirname "$_tower_src")" && pwd)"
    _tower_src="$(readlink "$_tower_src")"
    [[ "$_tower_src" == /* ]] || _tower_src="$_tower_dir/$_tower_src"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_tower_src")" && pwd)"
unset _tower_src _tower_dir
TOWER_SCRIPT_NAME="tower.sh"

# shellcheck source=../lib/common.sh
source "$SCRIPT_DIR/../lib/common.sh"

# Show help
show_help() {
    cat <<'EOF'
claude-tower - Parallel Claude Code Orchestrator

Usage: tower.sh list|capture|send|add|rename|done|stop|open|ask|group|profile|project new|project add|project rm|project list|delete|restore|tile|help

Commands:
  (default)     Launch Navigator UI
  list          List all sessions
    --long        Tab-separated: id state name title dir transcript
    --json        JSON array: id state wait name title dir transcript last_activity
    --state S     Only state S (dormant, active, busy, dead, ...): ids only
    --done        Only sessions marked done (ids only without --json)
    --not-done    Only the others
    --group G     Only sessions in group G (name or id)
  capture       Print the last lines of a running session's screen
    SESSION_ID    Session to read
    --lines N     How many non-empty lines (default 40)
  send          Type a message into a running session and submit it; a done
                session that was stopped is started again first
    SESSION_ID TEXT       Text to send; a /skill command works the same way
    --text-file PATH      Text from a file (- = stdin)
    --force               Send even while a permission prompt is on screen
  add           Add an existing session or start a new one
  rename        Set the Navigator display name of a session
    NAME          New name (omit the session inside a Tower pane)
    --session ID  Target session (required outside a Tower pane)
    --clear       Remove the name, back to the first-prompt title
  done          Mark a session done: the owner reads the summary, then removes it
    --summary TEXT        Short summary: purpose, what was done, result
    --summary-file PATH   Summary from a file (- = stdin)
    --show                Print the summary
    --clear               Take the done mark off
    --session ID          Target session (required outside a Tower pane)
  stop          End the processes of done sessions to free their memory. They
                stay listed as done; opening one continues its conversation.
                Tower does this by itself a minute after a session is done,
                unless something would be lost (see its card). This is for
                sessions done before, or to not wait. Prints per session:
                stopped, later (once the reason is gone) or kept; id; name; reason
    SESSION_ID...         Done sessions to stop
    --done                Every done session
    --dry-run             Only print what would be done
  open          Start a new session in a directory (in the background)
    DIR           Project directory
    --prompt TEXT        First prompt for the new session
    --prompt-file PATH   First prompt from a file (- = stdin)
    --wait               With a prompt: also print delivered, needs_approval
                         (a start-up dialog waits for you) or timeout
    --profile NAME       Start with profile NAME (see "tower profile")
    --group G            Put it in group G; add --conductor to make it the
                         group's conductor. A session opened from a conductor
                         joins that group by itself (--no-group: it does not)
  ask start DIR Ask a throwaway Claude in DIR; prints a run id at once.
                It may read and edit files; anything needing approval is refused.
                No Tower session is left: the record is ~/.claude-tower/ask
    --timeout S          Time limit, 1-900 seconds (default 300)
    --question-file PATH Question from a file (- = stdin); else the arguments
    --profile NAME       Run with profile NAME (default: the whole-Tower default)
  ask show ID   State (running, ok, timeout, failed), answer, refused calls,
                and the Claude session id (its transcript is kept)
    --wait S      Wait up to S seconds for a running one
    --json        As JSON
  ask list      Every kept run, newest first (--json for JSON)
  group         Sessions working towards one result, with one conductor at most.
                A session is in one group or none; groups may span projects.
                When a session in it is done, Tower types one line starting
                with [tower] into the conductor's session (it waits while the
                conductor is dormant, done, asking something or being typed in)
    new NAME [--conductor SESSION]   Make a group; prints its id
    list [--json]                    Name, id, conductor, number of sessions
    join GROUP [--session ID]        Move a session into it
    leave [--session SESSION]        Take a session out of its group
    conductor GROUP [--session ID | --clear]
    profile GROUP NAME               The group's default profile for new
                                     sessions (a conductor skips it)
    profile GROUP --clear            No group default
    rename GROUP NEW_NAME
    rm GROUP [--force]               --force: even with sessions left in it
  profile       Provider profiles: a name for a set of environment variables
                that Claude Code reads (its endpoint, model and credentials).
                Write one as KEY=VALUE lines in ~/.claude-tower/profiles/<name>.env;
                secret values come from a file: ANTHROPIC_AUTH_TOKEN=@file:/path.
                The name `claude` is reserved and sets nothing.
    list [--json]        Every profile, claude included: name, the default
                         mark, its endpoint and model, and why one is unusable
    default [NAME]       Show the whole-Tower default, or set it
    switch NAME --session ID [--force]
                         Move a running session to NAME, keeping its
                         conversation; a dormant one only records the change
  project new   Create DIR under ~/working, git init, start its first session
    NAME          Project name (one path component)
    --in PARENT   Parent directory instead of ~/working
    --prompt / --prompt-file / --profile / --group / --no-group  as for open
  project add   Put DIR on the Navigator list without starting a session
    DIR           Existing directory; a worktree adds its repository
  project rm    Remove a project from the Navigator list (no sessions there)
    DIR           Project directory; the directory itself is untouched
  project list  Directories a session can be started in: the Navigator list,
                then those under ~/working (no worktrees), one per line
    --json        JSON array: name dir registered
  delete (rm)   Delete session
    SESSION_ID    Session to delete
    --force       Skip confirmation
  restore       Restore dormant sessions (a menu when no id is given)
    SESSION_ID... Sessions to restore; one failing does not stop the rest
  tile          Launch Tile mode
  help          Show this help

Session States:
  ◉ Running     Claude is actively working
    Idle        Claude is waiting for input (no icon)
  ! Exited      Claude process has exited
  ○ Dormant     Not running; restore starts it again
  ✔ Done        Finished; read its summary, then delete it

Key Bindings (in Navigator):
  j/k           Navigate sessions
  Enter         Attach to session
  i             Input mode (send command)
  t             Tile mode (view all)
  v             By project / by group
  /, n/N        Search, next/previous match
  a             New session
  d             Delete session
  r             Restart Claude
  ?             Help
  Esc/q         Exit

Examples:
  tower.sh                           # Launch Navigator
  tower.sh list                      # List all sessions
  tower.sh restore feat-login        # Restore a dormant session
  tower.sh delete feat-login         # Delete session
  tower.sh rename "payments 移行"     # Rename the session you are in
  tower.sh open ~/working/foo --prompt-file -   # New session there, prompt from stdin
  tower.sh project new bar           # ~/working/bar + git init + first session

EOF
}

# Main command handler
main() {
    local cmd="${1:-}"

    case "$cmd" in
        "" | navigator)
            # Default: Launch Navigator
            "$SCRIPT_DIR/navigator.sh"
            ;;
        list)
            shift
            if [[ $# -eq 0 ]]; then
                "$SCRIPT_DIR/session-list.sh" pretty
            else
                "$SCRIPT_DIR/session-list.sh" "$@"
            fi
            ;;
        capture)
            shift
            exec "$SCRIPT_DIR/session-capture.sh" "$@"
            ;;
        send)
            shift
            exec "$SCRIPT_DIR/session-send.sh" "$@"
            ;;
        add)
            shift
            exec "$SCRIPT_DIR/session-add.sh" "$@"
            ;;
        rename)
            shift
            exec "$SCRIPT_DIR/session-rename.sh" "$@"
            ;;
        done)
            shift
            exec "$SCRIPT_DIR/session-done.sh" "$@"
            ;;
        stop)
            shift
            exec "$SCRIPT_DIR/session-stop.sh" "$@"
            ;;
        open)
            shift
            exec "$SCRIPT_DIR/session-open.sh" "$@"
            ;;
        ask)
            shift
            exec "$SCRIPT_DIR/ask.sh" "$@"
            ;;
        group)
            shift
            exec "$SCRIPT_DIR/group.sh" "$@"
            ;;
        profile)
            shift
            exec "$SCRIPT_DIR/profile.sh" "$@"
            ;;
        project)
            shift
            case "${1:-}" in
                new)
                    shift
                    exec "$SCRIPT_DIR/project-new.sh" "$@"
                    ;;
                add)
                    shift
                    exec "$SCRIPT_DIR/project-add.sh" "$@"
                    ;;
                rm)
                    shift
                    exec "$SCRIPT_DIR/project-rm.sh" "$@"
                    ;;
                list)
                    shift
                    exec "$SCRIPT_DIR/project-list.sh" "$@"
                    ;;
                *)
                    handle_error "Unknown project subcommand: ${1:-<none>} (expected: new, add, rm or list)"
                    echo "Run 'tower.sh help' for usage"
                    exit 2
                    ;;
            esac
            ;;
        delete | rm | remove)
            shift
            "$SCRIPT_DIR/session-delete.sh" "$@"
            ;;
        restore)
            shift
            "$SCRIPT_DIR/session-restore.sh" "$@"
            ;;
        tile)
            "$SCRIPT_DIR/tile.sh"
            ;;
        help | --help | -h)
            show_help
            ;;
        *)
            handle_error "Unknown command: $cmd"
            echo "Run 'tower.sh help' for usage"
            exit 1
            ;;
    esac
}

main "$@"
