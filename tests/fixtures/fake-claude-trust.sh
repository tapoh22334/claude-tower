#!/usr/bin/env bash
# A stand-in for claude that starts at the folder-trust dialog (#194), drawn
# as Claude Code 2.1.336 draws it: no numbers, the cursor on "No, exit".
#   fake-claude-trust.sh <projects-dir> [--lag] --session-id <uuid> [prompt]
#   fake-claude-trust.sh <projects-dir> [--lag] --resume <uuid>
# Accepting writes <projects-dir>/fake/<uuid>.jsonl, as Claude does once it
# takes the first prompt, and shows the prompt. "No, exit" exits. Every key
# is logged to <projects-dir>/keys.log. --lag keeps the dialog on screen for
# 1.5 s after Enter, like a slow redraw.
projects="$1"
shift
uuid="" prompt="" lag=0
while (($#)); do
    case "$1" in
        --session-id | --resume) uuid="$2"; shift 2 ;;
        --lag) lag=1; shift ;;
        *) prompt="$1"; shift ;;
    esac
done
log() { printf '%s\n' "$*" >>"$projects/keys.log"; }
sel=0
draw() {
    clear
    # The line the shell showed the command on stays above the dialog, and
    # a zsh prompt starts it with the same ❯ as the dialog's cursor.
    printf '❯ claude --session-id %s\n' "$uuid"
    printf '────────────────────────────────\n'
    printf ' Accessing workspace:\n\n %s\n\n' "$PWD"
    printf " Claude Code'll be able to read, edit, and execute files here.\n\n"
    if ((sel == 0)); then
        printf ' ❯ No, exit\n   Yes, I trust this folder\n'
    else
        printf '   No, exit\n ❯ Yes, I trust this folder\n'
    fi
    printf '\n Enter to confirm · Esc to cancel\n'
}
stty -echo -icanon 2>/dev/null
draw
while IFS= read -rsn1 k; do
    case "$k" in
        $'\e')
            read -rsn2 -t 0.1 rest
            log "key $rest"
            case "$rest" in
                '[A') sel=0 ;;
                '[B') sel=1 ;;
            esac
            draw
            ;;
        '')
            log "ENTER sel=$sel"
            ((lag)) && sleep 1.5
            if ((sel == 1)); then
                clear
                mkdir -p "$projects/fake"
                printf '{"type":"user","cwd":"%s","message":{"role":"user","content":"%s"}}\n' \
                    "$PWD" "$prompt" >"$projects/fake/$uuid.jsonl"
                printf '❯ %s\n' "$prompt"
                exec sleep 60
            fi
            clear
            exit 0
            ;;
    esac
done
