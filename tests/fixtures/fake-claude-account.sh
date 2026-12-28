#!/usr/bin/env bash
# A stand-in for claude resumed with another credential than the conversation
# was started with: the two dialogs of Claude Code 2.1.358 (#264).
#   fake-claude-account.sh <live-dir> <log> ... --resume|--session-id <uuid>
# "Using" names an API key when ANTHROPIC_AUTH_TOKEN is set, else a login.
# The first start (nothing logged yet) shows no dialog. Every Enter is logged.
# FAKE_LAG: seconds before each key shows; the cursor wraps round, as a menu may.
# FAKE_NEW_ID: the id the copy runs under, written FAKE_ID_LAG seconds late.
live="$1" out="$2"
shift 2
id="" prev=""
for a in "$@"; do
    [[ "$prev" == --resume || "$prev" == --session-id ]] && id="$a"
    prev="$a"
done
printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive"}' "$$" "$id" "$PWD" >"$live/$$.json"
first=1
[[ -s "$out" ]] && first=0
echo "start" >>"$out"
clear
if ((first)); then echo 'ready'; exec sleep 300; fi
using='someone@example.com'
[[ -n "${ANTHROPIC_AUTH_TOKEN:-}" ]] && using='API key (ANTHROPIC_AUTH_TOKEN)'
[[ -n "${FAKE_USING:-}" ]] && using="$FAKE_USING"
page=choose sel=0
draw() {
    local a=' ❯ ' b='   '
    ((sel)) && a='   ' b=' ❯ '
    clear
    printf '❯ claude --resume %s\n▔▔▔▔▔▔▔▔\n' "$id"
    if [[ "$page" == choose ]]; then
        printf '  This session belongs to another account\n\n  Started as    x\n  Using         %s\n\n' "$using"
        printf ' %sExit Claude Code\n %sCopy to %s and continue\n' "$a" "$b" "$using"
    else
        printf '  Copy this session to %s?\n\n  Continuing shares its history.\n\n' "$using"
        printf ' %sContinue\n %sGo Back\n' "$a" "$b"
    fi
    printf '\n  enter to confirm · esc to exit\n'
}
stty -echo -icanon 2>/dev/null
draw
while IFS= read -rsn1 k; do
    case "$k" in
        $'\e')
            read -rsn2 -t 0.1 rest
            [[ -n "${FAKE_LAG:-}" ]] && sleep "$FAKE_LAG"
            [[ "$rest" == '['[AB] ]] && sel=$((1 - sel))
            draw
            ;;
        '')
            echo "enter $page $sel" >>"$out"
            if [[ "$page$sel" == choose1 ]]; then
                page=confirm sel=1
                draw
            elif [[ "$page$sel" == confirm0 ]]; then
                clear
                echo copied
                if [[ -n "${FAKE_NEW_ID:-}" ]]; then
                    sleep "${FAKE_ID_LAG:-0}"
                    printf '{"pid":%s,"sessionId":"%s","cwd":"%s","kind":"interactive"}' "$$" "$FAKE_NEW_ID" "$PWD" >"$live/$$.json"
                fi
                echo copied >>"$out"
                exec sleep 300
            else
                exit 0
            fi
            ;;
    esac
done
