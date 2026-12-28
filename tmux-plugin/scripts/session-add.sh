#!/usr/bin/env bash
# session-add.sh - Unified add/new flow.
# Pick an existing Claude session (or [new]) via $TOWER_FINDER (fzf default,
# numbered fallback), register it, and start it in tmux.
# --print-id: print the tower_<uuid> id on stdout on success (for Navigator).
# --id <uuid>: start under this id (Navigator seats the row before starting).
# --group <group>: put the session in that group (#239); --no-group in none.
#   Without either, one added from a conductor's pane joins its group.
# --prompt-file <path>: with --fork-dir, a file whose text becomes Claude's
#   first prompt; it is moved to <id>.prompt in the metadata dir.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../lib/common.sh"

PRINT_ID=0
MODE="pick" # pick (default) | fork-dir | new-in-dir | in-dir
FORK_DIR=""
TARGET_DIR=""
SESSION_NAME="" PRESET_UUID="" PROMPT_TMP="" GROUP="" NO_GROUP=0
TOWER_PROFILE_WANT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --print-id) PRINT_ID=1 ;;
        --profile)
            if [[ -z "${2:-}" || "${2}" == -* ]]; then
                handle_error "--profile needs a profile name"
                exit 1
            fi
            TOWER_PROFILE_WANT="$2"
            shift
            ;;
        --fork-dir)
            MODE="fork-dir"
            FORK_DIR="${2:-}"
            shift
            ;;
        --id) PRESET_UUID="${2:--}" && shift $(($# > 1)) ;;
        --new-in-dir) MODE="new-in-dir" ;;
        --no-group) NO_GROUP=1 ;;
        --group)
            if [[ -z "${2:-}" ]]; then
                handle_error "--group needs a group name or id"
                exit 1
            fi
            GROUP="$2"
            shift
            ;;
        --prompt-file)
            if [[ -z "${2:-}" || ! -f "$2" ]]; then
                handle_error "--prompt-file needs an existing file"
                exit 1
            fi
            PROMPT_TMP="$2"
            shift
            ;;
        -n | --name)
            # Refuse to swallow the next flag as a name: `-n --print-id` would
            # otherwise consume --print-id and leave the caller wondering why
            # nothing was printed.
            if [[ -z "${2:-}" || "${2}" == -* ]]; then
                handle_error "$1 needs a name"
                exit 1
            fi
            SESSION_NAME="$2"
            shift
            ;;
        -*)
            handle_error "Unknown option: $1"
            exit 1
            ;;
        *)
            # A bare path: start a session there without opening the picker.
            # `tower add .` promised this in its help long before anything
            # parsed it — the argument was silently dropped and the picker
            # opened instead.
            if [[ -n "$TARGET_DIR" ]]; then
                handle_error "Only one directory can be given (got '$TARGET_DIR' and '$1')"
                exit 1
            fi
            MODE="in-dir"
            TARGET_DIR="$1"
            ;;
    esac
    shift
done
[[ -z "$PRESET_UUID" ]] || { [[ "$MODE" == fork-dir && "$PRESET_UUID" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] &&
    ! has_metadata "tower_$PRESET_UUID" && ! session_tmux has-session -t "tower_$PRESET_UUID" 2>/dev/null; } ||
    { handle_error "--id needs --fork-dir and an unused lowercase uuid (got '$PRESET_UUID')"; exit 1; }

NEW_SENTINEL="[new]    Start a new session"

# ---------------------------------------------------------------------------
# Terminal prompts
#
# Navigator runs its key loop with `stty -echo` so j/k never paint the list,
# and it hands the terminal to this script in that state. fzf does not undo
# it: it restores the termios it found, which is echo-off. Every line prompt
# therefore turns echo back on itself, or the user types blind. Navigator
# re-disables echo when the sub-flow returns (_return_from_subflow).
#
# read -e routes the line through readline, which is what makes Tab complete
# file names in the Directory prompt. Bash only uses readline when stdin is a
# terminal, so under a pipe (tests) it degrades to a plain read.
#
# TOWER_TTY: where prompts read from. /dev/tty in real use; tests point it at
# /dev/stdin to drive the prompts from a heredoc.
# ---------------------------------------------------------------------------
TOWER_TTY="${TOWER_TTY:-/dev/tty}"

tty_echo_on() {
    [[ "$TOWER_TTY" == /dev/tty ]] || return 0
    stty echo <"$TOWER_TTY" 2>/dev/null || true
}

# read_line VAR PROMPT — prompt to the terminal, one line into VAR. Fails at
# EOF. The prompt and readline's echo go to stderr, and the Navigator pane's
# stderr is now a log file (navigator-list.stderr.log) — so they are sent to
# the tty explicitly, or the person types blind into an empty pane (#23
# again, by a different route).
read_line() {
    local __var="$1" __prompt="${2:-}"
    tty_echo_on
    if [[ "$TOWER_TTY" == /dev/tty ]]; then
        # shellcheck disable=SC2229,SC2094  # the tty is a device, not a file
        read -e -r -p "$__prompt" "$__var" <"$TOWER_TTY" 2>"$TOWER_TTY"
    else
        # shellcheck disable=SC2229
        read -e -r -p "$__prompt" "$__var" <"$TOWER_TTY"
    fi
}

# Where prompt text (not data) goes: the tty in real use, stderr under test.
_prompt_out() {
    if [[ "$TOWER_TTY" == /dev/tty ]]; then
        cat >"$TOWER_TTY"
    else
        cat >&2
    fi
}

have_fzf() {
    # A user-set TOWER_FINDER other than fzf means "not the fzf UI", so the
    # directory picker (which relies on fzf-only flags) steps aside too.
    # And fzf needs a terminal to draw on: with no tty (a pipe-driven run)
    # it exits with an error that must not be mistaken for a pick.
    local finder="${TOWER_FINDER:-fzf}"
    [[ "${finder%% *}" == fzf ]] || return 1
    command -v fzf >/dev/null 2>&1 || return 1
    { : <"$TOWER_TTY"; } 2>/dev/null
}

# stdin: id \t mtime \t cwd  ->  "abcd  dirname  first prompt…  (2m ago)"
# The title (first user prompt, via get_session_title) is what tells apart
# sessions sharing a directory; the short id is only for resolution.
format_candidate_lines() {
    local id mtime cwd short reltime dir title
    while IFS=$'\t' read -r id mtime cwd; do
        short="${id:0:4}"
        reltime=$(format_relative_time "$mtime")
        dir=$(basename -- "$cwd")
        title=$(get_session_title "$id" 2>/dev/null) || title=""
        # Keep the line single-line and short; tabs would break resolution.
        # JSON strings carry newlines/tabs as literal \n / \t escapes.
        title="${title//\\n/ }"
        title="${title//\\t/ }"
        title="${title//$'\t'/ }"
        [[ ${#title} -gt 48 ]] && title="${title:0:47}…"
        printf '%s  %-18s %s  (%s)\n' "$short" "$dir" "$title" "$reltime"
    done
}

# Numbered fallback picker: candidates on stdin, chosen line on stdout.
pick_with_numbers() {
    local -a lines=()
    local line
    while IFS= read -r line; do
        lines+=("$line")
    done
    local i
    for i in "${!lines[@]}"; do
        printf '%2d) %s\n' "$((i + 1))" "${lines[$i]}"
    done | _prompt_out
    local choice
    read_line choice "$(printf 'Select [1-%d], empty to cancel (install fzf for fuzzy search): ' "${#lines[@]}")" || return 1
    [[ "$choice" =~ ^[0-9]+$ ]] || return 1
    ((choice >= 1 && choice <= ${#lines[@]})) || return 1
    echo "${lines[$((choice - 1))]}"
}

# Run the finder (or fallback). Candidates on stdin, selection on stdout.
# Silent fallback to the numbered picker is only for our own fzf default;
# when the user explicitly set TOWER_FINDER and its binary is missing, warn
# loudly on stderr but still fall back so the flow remains usable.
run_picker() {
    local finder="${TOWER_FINDER:-fzf --height=80% --reverse --no-multi}"
    local finder_bin="${finder%% *}"
    if command -v "$finder_bin" >/dev/null 2>&1; then
        eval "$finder"
    else
        if [[ -n "${TOWER_FINDER:-}" ]]; then
            handle_warning "TOWER_FINDER not found: $finder_bin — using the numbered picker"
        fi
        pick_with_numbers
    fi
}

# Resolve a picked display line back to the full session id.
# Candidates and their rendered lines are index-aligned, and the SAME
# rendered text shown to the picker is passed back in — never re-rendered,
# so the short id stays display-only (its length never affects resolution)
# and a relative time ticking over while the user browses cannot break the
# match. Two candidates only clash if their entire rendered lines are
# identical; refuse rather than guess in that case.
# $1 = picked line; $2 = rendered lines (as shown); candidates on stdin
resolve_picked_id() {
    local picked="$1" rendered="$2"
    local -a ids=() lines=()
    local line id _rest
    while IFS=$'\t' read -r id _rest; do
        ids+=("$id")
    done
    while IFS= read -r line; do
        lines+=("$line")
    done <<<"$rendered"
    local i match=""
    for i in "${!lines[@]}"; do
        if [[ "${lines[$i]}" == "$picked" ]]; then
            if [[ -n "$match" ]]; then
                handle_error "Ambiguous selection"
                return 1
            fi
            match="${ids[$i]}"
        fi
    done
    [[ -n "$match" ]] || return 1
    echo "$match"
}

# ---------------------------------------------------------------------------
# New-session directory
#
# prompt_new_directory DEFAULT  ->  chosen directory on stdout
#   = ask (fzf picker, or a readline prompt without fzf)
#   + resolve_directory_choice (default / "+" worktree / ~ / relative /
#     create-if-missing)
# ---------------------------------------------------------------------------

# Candidate directories for the picker, most likely first: the default (the
# caller's cwd), its immediate subdirectories, then every directory a Claude
# session has been seen in. Deduped, hidden entries skipped.
dir_candidates() {
    local default_dir="$1" d
    {
        printf '%s\n' "$default_dir"
        for d in "$default_dir"/*/; do
            [[ -d "$d" ]] || continue
            printf '%s\n' "${d%/}"
        done
        list_project_dirs 2>/dev/null || true
    } | awk 'NF && !seen[$0]++'
}

# Preview command for the picker: a shallow tree of the highlighted
# directory, with whatever tool is around.
_dir_preview_cmd() {
    if command -v tree >/dev/null 2>&1; then
        echo 'tree -C -L 2 --noreport {} 2>/dev/null | head -200'
    elif command -v eza >/dev/null 2>&1; then
        echo 'eza --tree -L 2 --color=always {} 2>/dev/null | head -200'
    else
        echo 'ls -1Fp --color=always {} 2>/dev/null | head -200'
    fi
}

# Interpret fzf --print-query output. Line 1 is the query, line 2 the
# selection (absent when nothing matched, or after the print-query action).
# A selection wins; otherwise the typed text is the answer — that is how a
# brand-new path gets in. Exit 130 is Esc/Ctrl-C; 0 (match) and 1 (no
# match) both carry an answer; anything else is fzf failing (2 = error)
# and must not be read as "take the default".
finder_choice() {
    local status="$1" out="$2" query selection
    case "$status" in
        0 | 1) ;;
        *) return 1 ;;
    esac
    query="${out%%$'\n'*}"
    if [[ "$out" == *$'\n'* ]]; then
        selection="${out#*$'\n'}"
        selection="${selection%%$'\n'*}"
    else
        selection=""
    fi
    if [[ -n "$selection" ]]; then
        echo "$selection"
    else
        echo "$query"
    fi
}

# fzf over dir_candidates. Enter takes the highlighted directory; typing a
# path that matches nothing and pressing Enter (or Ctrl-N at any time) uses
# the typed text as a new path. "+" typed as the query enters the worktree
# helper, exactly as in the plain prompt.
pick_directory_fzf() {
    local default_dir="$1" out status
    tty_echo_on
    out=$(dir_candidates "$default_dir" | fzf --height=80% --reverse --no-multi \
        --print-query \
        --prompt='Directory> ' \
        --header="$(printf 'Enter: use highlighted   Ctrl-N / no match + Enter: create typed path   "+": git worktree   Esc: cancel\nDefault: %s' "$default_dir")" \
        --bind 'ctrl-n:print-query' \
        --preview "$(_dir_preview_cmd)" --preview-window='right,50%,border-left')
    status=$?
    finder_choice "$status" "$out"
}

# Turn what the user typed or picked into a directory. Relative paths are
# taken against the default dir (the caller's cwd), not this script's $PWD,
# which inside Navigator is nowhere the user is thinking of.
resolve_directory_choice() {
    local dir="$1" default_dir="$2"
    if [[ -z "$dir" ]]; then
        echo "$default_dir"
        return 0
    fi
    if [[ "$dir" == "+" ]]; then
        _new_worktree "$default_dir"
        return $?
    fi
    dir="${dir/#\~/$HOME}"
    [[ "$dir" == /* ]] || dir="${default_dir%/}/$dir"
    # Tab completion leaves "childA/"; keep the registry free of that noise.
    while [[ "$dir" == */ && "$dir" != / ]]; do dir="${dir%/}"; done

    # A path that doesn't exist yet is the common "start a brand-new
    # project" case. Offer to create it (mkdir -p is non-destructive: it
    # only adds directories, never touches existing ones). Declining leaves
    # $dir non-existent so start_new_session's own check aborts cleanly.
    if [[ ! -d "$dir" ]]; then
        local reply
        read_line reply "Directory does not exist. Create $dir? [y/N]: " || return 1
        case "$reply" in
            y | Y | yes | Yes)
                if ! mkdir -p -- "$dir" 2>/dev/null; then
                    handle_error "Could not create directory: $dir"
                    return 1
                fi
                ;;
        esac
    fi
    echo "$dir"
}

# "+" flow: a plain `git worktree add` wrapper — Tower does not track or
# clean up worktrees.
_new_worktree() {
    local default_dir="$1" repo wt_path branch
    read_line repo "Repository [$default_dir]: " || return 1
    repo="${repo:-$default_dir}"
    if ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
        handle_error "Not a git repository: $repo"
        return 1
    fi
    read_line wt_path "Worktree path: " || return 1
    [[ -n "$wt_path" ]] || return 1
    wt_path="${wt_path/#\~/$HOME}"
    # A relative path here is taken against the repo, not the caller's cwd,
    # and "../.." must not walk out of it: `git worktree add` will happily
    # create a tree anywhere on disk, which is not what "make me a worktree
    # of this repo" means to the person typing it.
    [[ "$wt_path" == /* ]] || wt_path="${repo%/}/$wt_path"
    if ! validate_path_within "$wt_path" "$repo"; then
        handle_error "Worktree path must stay inside $repo"
        return 1
    fi
    read_line branch "Branch [tower/${wt_path##*/}]: " || return 1
    branch="${branch:-tower/${wt_path##*/}}"
    # Branch names go to `git worktree add -b`; git rejects a bad one, but
    # it also treats a leading dash as an option, so refuse those outright.
    if [[ "$branch" == -* ]]; then
        handle_error "Branch name cannot start with '-' (git would read it as an option): $branch"
        return 1
    fi
    if ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
        handle_error "Not a valid git branch name: $branch (no spaces, '..', '~', '^', ':' or a trailing '.')"
        return 1
    fi
    if ! git -C "$repo" worktree add -b "$branch" "$wt_path" >&2; then
        handle_error "git worktree add failed"
        return 1
    fi
    echo "$wt_path"
}

# Prompt for the new-session directory. Default: caller pane cwd (or $PWD).
prompt_new_directory() {
    local default_dir="${1:-$PWD}"
    local raw
    if have_fzf; then
        raw=$(pick_directory_fzf "$default_dir") || return 1
    else
        # Readline completes against the process cwd, and a relative answer
        # is resolved against the default dir — so complete from there too,
        # or Tab would offer paths the answer is not going to mean.
        raw=$(
            cd -- "$default_dir" 2>/dev/null || true
            read_line raw "Directory [$default_dir] (Tab completes; \"+\" = new git worktree, new path = create): " || exit 1
            printf '%s\n' "$raw"
        ) || return 1
    fi
    resolve_directory_choice "$raw" "$default_dir"
}

# Start a brand-new session in an explicit directory, no prompts.
# Backs both --fork-dir (dir from the caller) and --new-in-dir (dir from
# the project picker).
start_session_in_dir() {
    local dir="$1" name="${2:-}" uuid="${PRESET_UUID:-}"
    if [[ -z "$dir" || ! -d "$dir" ]]; then
        handle_error "Directory not found: ${dir:-<empty>}"
        return 1
    fi
    [[ -n "$uuid" ]] || uuid=$(generate_uuid) || return 1
    local prompt_file=""
    if [[ -n "$PROMPT_TMP" ]]; then
        ensure_metadata_dir
        prompt_file="${TOWER_METADATA_DIR}/tower_${uuid}.prompt"
        mv -f "$PROMPT_TMP" "$prompt_file" || return 1
    fi
    profile_new_set
    if ! start_claude_session "tower_${uuid}" "$dir" "new" "$prompt_file" "" "$PROFILE_NEW" >&2; then
        [[ -n "$prompt_file" ]] && rm -f "$prompt_file"
        return 1
    fi
    save_metadata "tower_${uuid}" "$name" "$dir"
    mark_session_new "tower_${uuid}"
    group_place_new "tower_${uuid}"
    [[ "$PRINT_ID" -eq 1 ]] && echo "tower_${uuid}"
    return 0
}

start_new_session() {
    local default_dir="${TOWER_ADD_DEFAULT_DIR:-$PWD}"
    local dir uuid name
    dir=$(prompt_new_directory "$default_dir") || return 1
    if [[ ! -d "$dir" ]]; then
        handle_error "Directory not found: $dir"
        return 1
    fi
    read_line name "Name (optional): " || name=""
    uuid=$(generate_uuid) || return 1
    profile_new_set
    start_claude_session "tower_${uuid}" "$dir" "new" "" "" "$PROFILE_NEW" >&2 || return 1
    save_metadata "tower_${uuid}" "$name" "$dir"
    mark_session_new "tower_${uuid}"
    group_place_new "tower_${uuid}"
    [[ "$PRINT_ID" -eq 1 ]] && echo "tower_${uuid}"
    return 0
}

add_existing_session() {
    local claude_id="$1"
    if ! [[ "$claude_id" =~ ^[0-9a-f-]{36}$ ]]; then
        handle_error "Invalid session id: $claude_id"
        return 1
    fi
    local jsonl cwd
    if ! jsonl=$(find_session_jsonl "$claude_id"); then
        handle_error "Transcript not found for $claude_id"
        return 1
    fi
    cwd=$(get_session_cwd "$jsonl" || true)
    if [[ -z "$cwd" || ! -d "$cwd" ]]; then
        handle_error "Directory not found: ${cwd:-unknown}"
        return 1
    fi
    # Not the default: it is for new sessions, and an existing conversation
    # goes to another endpoint only when that is asked for by name.
    PROFILE_NEW="${TOWER_PROFILE_WANT:-$PROFILE_CLAUDE}"
    start_claude_session "tower_${claude_id}" "$cwd" "resume" "" "" "$PROFILE_NEW" >&2 || return 1
    # No launch_dir: this session was found *via* its transcript, so the
    # fallback can never be needed. Recording one anyway would only leave a
    # stale copy to be believed later, if that transcript is ever cleaned up.
    save_metadata "tower_${claude_id}"
    group_place_new "tower_${claude_id}"
    [[ "$PRINT_ID" -eq 1 ]] && echo "tower_${claude_id}"
    return 0
}

main() {
    group_choose_new "$GROUP" "$NO_GROUP" 0 || exit 1
    if [[ "$MODE" == "in-dir" ]]; then
        local dir="${TARGET_DIR/#\~/$HOME}"
        [[ -d "$dir" ]] || { handle_error "Directory not found: $TARGET_DIR"; return 1; }
        dir=$(cd "$dir" && pwd) || return 1
        start_session_in_dir "$dir" "$SESSION_NAME"
        return $?
    fi
    if [[ "$MODE" == "fork-dir" ]]; then
        start_session_in_dir "$FORK_DIR"
        return $?
    fi
    if [[ "$MODE" == "new-in-dir" ]]; then
        local dir
        dir=$(list_project_dirs | run_picker) || return 1
        [[ -n "$dir" ]] || return 1
        start_session_in_dir "$dir"
        return $?
    fi

    local candidates rendered="" picked
    candidates=$(list_addable_sessions)
    # Render exactly once; the picker shows these lines and resolution
    # matches against these same lines.
    if [[ -n "$candidates" ]]; then
        rendered=$(format_candidate_lines <<<"$candidates")
    fi

    picked=$(
        {
            echo "$NEW_SENTINEL"
            # if-form, not `[[ ... ]] &&`: with zero candidates the &&-chain
            # exits 1 and pipefail fails the whole pipeline even though
            # run_picker succeeded, aborting a valid [new] pick.
            if [[ -n "$rendered" ]]; then
                printf '%s\n' "$rendered"
            fi
        } | run_picker
    ) || return 1
    [[ -n "$picked" ]] || return 1

    if [[ "$picked" == "$NEW_SENTINEL" ]]; then
        start_new_session
    else
        local claude_id
        claude_id=$(resolve_picked_id "$picked" "$rendered" <<<"$candidates") || {
            handle_error "Could not resolve selection"
            return 1
        }
        add_existing_session "$claude_id"
    fi
}

# Guarded so tests can source the functions without running the flow.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
