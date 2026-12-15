#!/usr/bin/env bash
# Acceptance runner for 009-list-cpu-round2. The behaviour scenarios run as
# tests/test_acceptance_009.bats (@test name = scenario name); the scenarios
# marked "# compare" in the feature file run in compare.sh, against BASE (a
# worktree of the commit before the change) on this machine's sessions.
# Writes results.json in the form run-acceptance.sh expects (VF_RESULT_DIR);
# the TAP output is kept as evidence.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
OUT="${VF_RESULT_DIR:-$HERE/results/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT/evidence"
TAP="$OUT/evidence/bats.tap"
CMP="$OUT/evidence/compare.tap"
(cd "$ROOT" && bats --formatter tap tests/test_acceptance_009.bats) >"$TAP" 2>&1
rc=$?
"$HERE/compare.sh" >"$CMP" 2>&1
crc=$?
python3 - "$HERE/009-list-cpu-round2.feature" "$TAP" "$CMP" "$OUT/results.json" "$(basename "$OUT")" <<'PY'
import json, re, sys
feature, tap, cmp_, out, run = sys.argv[1:6]
tags, pending, current = {}, [], None
for line in open(feature, encoding="utf-8"):
    s = line.strip()
    if s.startswith("@"):
        pending += s.split()
    elif s.startswith("シナリオ"):
        current = s.split(":", 1)[1].strip()
        tags[current] = pending
        pending = []
status = {}
for f in (tap, cmp_):
    for line in open(f, encoding="utf-8"):
        m = re.match(r"^(ok|not ok) \d+ (.*?)(?: # skip.*)?$", line.rstrip())
        if m:
            status[m.group(2).strip()] = "pass" if m.group(1) == "ok" else "fail"
scen = []
for name, t in tags.items():
    scen.append({"name": name, "status": status.get(name, "fail"),
                 "requirements": [x[1:] for x in t if x.startswith("@REQ-") or x.startswith("@NFR-")],
                 "userflow": next((x[1:] for x in t if x.startswith("@UF-")), "")})
    if name not in status:
        print(f"NO TEST FOR SCENARIO: {name}", file=sys.stderr)
json.dump({"run": run, "runner": "bats tests/test_acceptance_009.bats + acceptance/compare.sh", "scenarios": scen},
          open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
fails = [s["name"] for s in scen if s["status"] != "pass"]
print(f"scenarios: {len(scen)} pass: {len(scen)-len(fails)} fail: {len(fails)}")
for f in fails: print(f"  FAIL {f}")
sys.exit(1 if fails else 0)
PY
PYRC=$?
grep '^#' "$CMP" || true
[[ $rc -eq 0 && $crc -eq 0 && $PYRC -eq 0 ]]
