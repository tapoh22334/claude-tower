#!/usr/bin/env bash
# A stand-in for the program in a conductor's pane: draws an input box the way
# Claude Code does (❯, a no-break space, a dim suggestion, a rule below) and
# appends every submitted line to $1. With the word "ask" in $2 it shows a
# permission prompt first, until a line arrives; with "raise" one comes up
# right after the first text is typed, before its Enter; with "swallow" that
# prompt takes the text as well. Its process is not
# named after a shell, as the real one is not.
if [[ -z "${FAKE_CONDUCTOR:-}" ]]; then
    export FAKE_CONDUCTOR=1
    exec -a conductor bash "$0" "$@"
fi
log="$1"
box() {
    printf '\033[2J\033[H──────────\n\033[39m❯\xc2\xa0\033[2mTry "fix the tests"\033[0m\n──────────\n  ? for shortcuts\033[2;3H'
}
if [[ "${2:-}" == ask ]]; then
    printf 'Do you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel\n'
    IFS= read -r line && printf 'answer:%s\n' "$line" >>"$log"
fi
box
if [[ "${2:-}" == raise || "${2:-}" == swallow ]]; then
    stty -echo -icanon
    IFS= read -rn1 first
    typed="$first"
    while IFS= read -rt 0.1 -n1 c; do typed+="$c"; done
    printf '\033[2J\033[HDo you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel\n'
    while [[ ! -e "$log.answered" ]]; do sleep 0.1; done
    if [[ "$2" == raise ]]; then
        printf '\033[2J\033[H──────────\n❯\xc2\xa0%s\n──────────\n' "$typed"
        IFS= read -r line
        printf '%s%s\n' "$typed" "$line" >>"$log"
    fi
    stty echo icanon
    box
fi
while IFS= read -r line; do
    printf '%s\n' "$line" >>"$log"
    box
done
