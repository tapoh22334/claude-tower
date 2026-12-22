#!/usr/bin/env bash
# Acceptance runner for 010-mcp-list-projects.
# The `tower ask` scenarios run as tests/test_acceptance_010.bats (@test name =
# scenario name); the MCP scenarios run as the pytest function named in the
# scenario's trailing comment. Writes results.json in the form
# run-acceptance.sh expects (VF_RESULT_DIR); TAP and pytest output are kept as
# evidence.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
OUT="${VF_RESULT_DIR:-$HERE/results/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT/evidence"
TAP="$OUT/evidence/bats.tap"
PYT="$OUT/evidence/pytest.txt"
(cd "$ROOT" && bats --formatter tap tests/test_acceptance_010.bats) >"$TAP" 2>&1
rc=$?
(cd "$ROOT/mcp-server" && uv run --frozen --group dev pytest -v tests/test_tower_mcp.py -k 'list_projects or registered_project or listed_project') >"$PYT" 2>&1
prc=$?
python3 - "$HERE/010-mcp-list-projects.feature" "$TAP" "$PYT" "$OUT/results.json" "$(basename "$OUT")" <<'PY'
import json, re, sys
feature, tap, pyt, out, run = sys.argv[1:6]
tags, pytest_of, pending, current = {}, {}, [], None
for line in open(feature, encoding="utf-8"):
    s = line.strip()
    if s.startswith("@"):
        pending += s.split()
    elif s.startswith("シナリオ"):
        current = s.split(":", 1)[1].strip()
        tags[current] = pending
        pending = []
    elif s.startswith("# mcp-server/") and current:
        pytest_of[current] = s.split("::", 1)[1].strip()
status = {}
for line in open(tap, encoding="utf-8"):
    m = re.match(r"^(ok|not ok) \d+ (.*?)(?: # skip.*)?$", line.rstrip())
    if m:
        status[m.group(2).strip()] = "pass" if m.group(1) == "ok" else "fail"
py = {}
for line in open(pyt, encoding="utf-8"):
    m = re.search(r"::(test_\w+) (PASSED|FAILED|ERROR)", line)
    if m:
        py[m.group(1)] = "pass" if m.group(2) == "PASSED" else "fail"
scen = []
for name, t in tags.items():
    st = py.get(pytest_of[name], "fail") if name in pytest_of else status.get(name, "fail")
    scen.append({"name": name, "status": st,
                 "requirements": [x[1:] for x in t if x.startswith("@REQ-")],
                 "userflow": next((x[1:] for x in t if x.startswith("@UF-")), "")})
    if name not in pytest_of and name not in status:
        print(f"NO TEST FOR SCENARIO: {name}", file=sys.stderr)
json.dump({"run": run, "runner": "bats tests/test_acceptance_010.bats + pytest -k list_projects", "scenarios": scen},
          open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
fails = [s["name"] for s in scen if s["status"] != "pass"]
print(f"scenarios: {len(scen)} pass: {len(scen)-len(fails)} fail: {len(fails)}")
for f in fails: print(f"  FAIL {f}")
sys.exit(1 if fails else 0)
PY
PYRC=$?
[[ $rc -eq 0 && $prc -eq 0 && $PYRC -eq 0 ]]
