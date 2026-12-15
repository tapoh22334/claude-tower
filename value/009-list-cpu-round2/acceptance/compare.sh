#!/usr/bin/env bash
# compare.sh — the "# compare" scenarios of 009-list-cpu-round2: this tree
# against the tree before the change (BASE, a worktree of the commit before),
# on the machine's own sessions. Prints TAP lines named after the scenarios,
# and the numbers as # comments.
#
#   BASE=/path/to/worktree-before value/009-list-cpu-round2/acceptance/compare.sh
#
# Everything it writes goes to a scratch copy: the Navigator state and the
# registry are copied, the Navigator socket is a private one. The sessions
# socket is the real one, read only (list and capture). PROBE_SECONDS (30)
# is how long each isolated Navigator runs.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEW="$(cd "$HERE/../../.." && pwd)"
BASE="${BASE:?set BASE to a worktree of the commit before the change}"
PROBE_SECONDS="${PROBE_SECONDS:-30}"
W="$(mktemp -d "${TMPDIR:-/tmp}/tower-009-compare.XXXXXX")"
# A probe's rebuild can still be writing when its server goes: try twice.
trap 'rm -rf "$W" 2>/dev/null || { sleep 2; rm -rf "$W"; }' EXIT
mkdir -p "$W/state"
cp -r "${CLAUDE_TOWER_NAV_STATE_DIR:-/tmp/claude-tower}/." "$W/state/" 2>/dev/null || true
rm -f "$W/state"/list-json.cache* "$W/state/session-list.cache"
cp -r "${CLAUDE_TOWER_METADATA_DIR:-$HOME/.claude-tower/metadata}" "$W/meta"
rm -f "$W/meta"/*.log
export CLAUDE_TOWER_NAV_STATE_DIR="$W/state" CLAUDE_TOWER_METADATA_DIR="$W/meta"
export CLAUDE_TOWER_NAV_SOCKET="tower-009-cmp-$$" CLAUDE_TOWER_LIST_JSON_TTL=0
export CLAUDE_TOWER_SESSION_SOCKET="${CLAUDE_TOWER_SESSION_SOCKET:-claude-tower-sessions}"
n=0
tap() { n=$((n + 1)); if [[ "$1" == ok ]]; then echo "ok $n $2"; else echo "not ok $n $2"; fi; }

cat >"$W/dump.sh" <<'EOF'
ROOT=$1
SCRIPT_DIR=$ROOT/tmux-plugin/scripts
source "$ROOT/tmux-plugin/scripts/navigator-list.sh"
set +e; trap - ERR
export TOWER_TERM_COLS=60 TOWER_TERM_LINES=50
build_session_list
_serialize_session_state
EOF
nav() { bash "$W/dump.sh" "$1" 2>/dev/null; }
js() { "$1/tmux-plugin/scripts/tower.sh" list --json 2>/dev/null | python3 -c '
import json, sys
rows = json.load(sys.stdin)
for r in rows: r.pop("last_activity", None)
print(json.dumps(sorted(rows, key=lambda r: r["id"]), ensure_ascii=False, sort_keys=True))'; }

# 1. Same output. The sessions keep changing, so a pair is taken back to
# back, base then new then base: the new output must equal one neighbour.
same=fail
for try in 1 2 3; do
    b1=$(nav "$BASE"); n1=$(nav "$NEW"); b2=$(nav "$BASE")
    j1=$(js "$BASE"); k1=$(js "$NEW"); j2=$(js "$BASE")
    if [[ -n "$n1" && -n "$k1" && ( "$n1" == "$b1" || "$n1" == "$b2" ) && ( "$k1" == "$j1" || "$k1" == "$j2" ) ]]; then
        same=ok; echo "# output: identical on try $try ($(grep -c '^ROW' <<<"$n1") rows, $(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])))' "$k1") sessions)"; break
    fi
    echo "# output: try $try differed (sessions changing between runs?)"
done
tap "$same" "Navigator の一覧と tower list --json の出力は、変更前と同じである"

# 2. Forks of one Navigator build, median of 3.
forks() {
    local i out
    for i in 1 2 3; do
        strace -f -qq -e trace=clone,clone3,fork,vfork -o "$W/st" bash "$W/dump.sh" "$1" >/dev/null 2>&1
        grep -cE '^[0-9]+ +(clone|clone3|fork|vfork)\(' "$W/st"
    done | sort -n | sed -n 2p
}
fb=$(forks "$BASE"); fn=$(forks "$NEW")
echo "# forks per build (median of 3): before $fb, after $fn"
if [[ "$fn" =~ ^[0-9]+$ ]] && ((fn < 200)); then tap ok "Navigator の一覧の作成 1 回の fork は 200 回未満である"; else tap fail "Navigator の一覧の作成 1 回の fork は 200 回未満である"; fi

# 3. The list loop's own CPU in an isolated, detached Navigator. Detached, so
# the new tree would skip its timed rebuilds: CLAUDE_TOWER_NAV_IDLE_REBUILD=1
# keeps both trees rebuilding, and the loop's own ticks are what is compared.
probe() {
    local root="$1" tag="$2" sock="tower-009-probe-$$-$2" p a s0 s1 c0 c1
    cat >"$W/launch-$tag.sh" <<EOF
export CLAUDE_TOWER_NAV_SOCKET=$sock CLAUDE_TOWER_NAV_IDLE_REBUILD=1
echo \$\$ >"$W/pid-$tag"
source "$root/tmux-plugin/scripts/navigator-list.sh"
main_loop
EOF
    tmux -L "$sock" new-session -d -s navigator -x 60 -y 50 "bash $W/launch-$tag.sh 2>/dev/null"
    sleep 6
    p=$(cat "$W/pid-$tag" 2>/dev/null)
    if [[ -z "$p" || ! -r /proc/$p/stat ]]; then tmux -L "$sock" kill-server 2>/dev/null; echo -1; return; fi
    read -ra a <"/proc/$p/stat"; s0=$((a[13] + a[14])); c0=$((a[15] + a[16]))
    sleep "$PROBE_SECONDS"
    read -ra a <"/proc/$p/stat"; s1=$((a[13] + a[14])); c1=$((a[15] + a[16]))
    tmux -L "$sock" kill-server 2>/dev/null
    echo "$((s1 - s0)) $((c1 - c0))"
}
declare -a pb=() pn=() cb=() cn=()
for i in 1 2 3; do
    read -r s c < <(probe "$BASE" "b$i"); pb+=("$s"); cb+=("$c")
    read -r s c < <(probe "$NEW" "n$i"); pn+=("$s"); cn+=("$c")
done
med() { printf '%s\n' "$@" | sort -n | sed -n 2p; }
mb=$(med "${pb[@]}"); mn=$(med "${pn[@]}")
echo "# loop's own CPU in ${PROBE_SECONDS}s (ticks, 100/s): before ${pb[*]} (median $mb), after ${pn[*]} (median $mn); children before ${cb[*]}, after ${cn[*]}"
if ((mb > 0 && mn >= 0 && mn * 2 <= mb)); then tap ok "隔離した Navigator の常駐のループ自身の CPU は、変更前の半分以下である"; else tap fail "隔離した Navigator の常駐のループ自身の CPU は、変更前の半分以下である"; fi
