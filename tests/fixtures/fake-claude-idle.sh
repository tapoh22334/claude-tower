#!/usr/bin/env bash
# A stand-in for an idle claude (#271): draws its input box and mode line, and
# logs every submitted line to $1/log. $1/show says what the screen has, read
# again twice a second: "shell" a running background shell on the mode line,
# "typed" text left in the input, "ask" a question, "ask-once" the same until
# a line comes, "resume" the question about a summary, "blank" no box, "turn"
# a turn in progress. $1/child makes it start a child that looks like a
# background shell of claude's.

# Under claude's name: tmux tells a program from a shell by it.
[[ -n "${FAKE_CLAUDE:-}" ]] || FAKE_CLAUDE=1 exec -a claude bash "$0" "$@"

dir="$1"
draw() {
    local mode="  ⏵⏵ auto mode on · ← 5 agents" typed=$'\033[2mTry "fix the tests"\033[0m' above="● Done."
    printf '\033[2J\033[H'
    case "$1" in
        shell) mode="  ⏵⏵ auto mode on · 1 background task · ← 5 agents" ;;
        typed) typed="half a sentence" ;;
        ask | ask-once) printf '────────────\nDo you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel\n'; return ;;
        resume) printf '────────────\nThis session is large.\n❯ 1. Resume from summary (instant, recommended)\n  2. Resume full session as-is\n'; return ;;
        blank) printf 'loading\n'; return ;;
        turn) above="✻ Working… (1m 19s · ↓ 3.8k tokens)" ;;
        thinking) above="✻ Running tests (unit)… (1h 2m 3s · thinking)" ;;
        stash) above="› Stashed (auto-restores after submit)" ;;
        mcp) mode="  ⏵⏵ auto mode on · 1 MCP task · ← 5 agents" ;;
    esac
    printf '%s\n\n────────────\n\033[39m❯\xc2\xa0%s\n────────────\n%s\033[4;3H' "$above" "$typed" "$mode"
}
[[ -e "$dir/child" ]] && bash -c 'exec -a "zsh -c source /h/.claude/shell-snapshots/x.sh" sleep 300' &
printf 'start %s\n' "$*" >>"$dir/log"
was="-"
while :; do
    now=$(cat "$dir/show" 2>/dev/null)
    if [[ "$now" != "$was" ]]; then
        draw "$now"
        was="$now"
    fi
    if [[ "$now" == resume ]]; then
        # Claude's menus take the digit without Enter.
        if IFS= read -rsn1 -t 0.5 line; then
            printf 'chose %s\n' "$line" >>"$dir/log"
            : >"$dir/show"
        fi
    elif IFS= read -rt 0.5 line; then
        printf '%s:%s\n' "${now:-box}" "$line" >>"$dir/log"
        [[ "$now" == ask-once ]] && : >"$dir/show"
        was="-"
    fi
done
