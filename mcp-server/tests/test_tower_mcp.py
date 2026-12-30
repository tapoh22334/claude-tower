"""tower_mcp against a fake tower CLI: the tools reshape the CLI and nothing more,
and the login allow-list refuses everyone not on it."""

import json
import os
import stat
import sys
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from fastmcp import Client
from fastmcp.exceptions import ToolError

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import tower_mcp  # noqa: E402

NOW = int(time.time())


@pytest.fixture
def fake_tower(tmp_path, monkeypatch):
    transcript = tmp_path / "t.jsonl"
    transcript.write_text(
        "\n".join(
            json.dumps(e)
            for e in [
                {"type": "user", "message": {"role": "user", "content": "決済の移行を進めて"}},
                {"type": "assistant", "message": {"content": [{"type": "text", "text": "テストが 2 件落ちています"}]}},
                {"type": "user", "message": {"content": [{"type": "tool_result", "content": "x"}]}},
                {"type": "user", "message": {"content": "<command-name>/clear</command-name>"}},
            ]
        )
        + "\n"
    )
    sessions = [
        {"id": "tower_aaa", "state": "active", "wait": "input", "attention": "needs_reply", "shells": 0, "agents": 0, "name": "payments 移行", "title": "決済の移行を進めて",
         "dir": "/w/payments", "transcript": str(transcript), "last_activity": NOW - 600},
        {"id": "tower_bbb", "state": "dormant", "wait": "", "name": "", "title": "音ライブラリ",
         "dir": "/w/sound", "transcript": "", "last_activity": NOW - 86400 * 3,
         "done": True, "done_at": NOW - 120, "summary": "目的: 音を揃える\n結果: 完了"},
        {"id": "tower_ccc", "state": "busy", "wait": "input", "attention": "background", "shells": 1, "agents": 0, "name": "tower CLI 拡張", "title": "x",
         "dir": "/w/claude-tower", "transcript": "", "last_activity": NOW - 5},
    ]
    (tmp_path / "list.json").write_text(json.dumps(sessions))
    log = tmp_path / "calls.log"
    script = tmp_path / "tower.sh"
    script.write_text(f"""#!/usr/bin/env bash
printf '%s\\n' "$*" >> {log}
case "$1" in
  list)
    if [[ "${{3:-}}" == --id ]]; then python3 -c "import json,sys; print(json.dumps([s for s in json.load(open(sys.argv[1])) if s['id']==sys.argv[2]]))" {tmp_path}/list.json "$4"
    else cat {tmp_path}/list.json; fi ;;
  capture) echo "screen of $2" ;;
  restore) shift; printf '%s\n' "$@" > {tmp_path}/restored.txt ;;
  project) cat {tmp_path}/projects.json 2>/dev/null || echo '[]' ;;
  delete)
    if [[ "$2" == tower_ccc ]]; then echo "Session does not exist: ccc" >&2; exit 1; fi
    printf '%s\n' "$2" >> {tmp_path}/deleted.txt ;;
  open) cat > {tmp_path}/prompt.txt; echo tower_new; if [[ "$*" == *--wait* ]]; then cat {tmp_path}/open-outcome 2>/dev/null || echo delivered; fi ;;
  done)
    if [[ "$3" == tower_ccc ]]; then echo "Session not registered: tower_ccc" >&2; exit 1; fi
    if [[ "$4" == --clear ]]; then : > {tmp_path}/cleared.txt; else cat > {tmp_path}/done.txt; fi; echo "$3" ;;
  group)
    # The record the real CLI keeps, in a file: enough of tower group to round-trip.
    python3 - {tmp_path}/groups.json "${{@:2}}" <<'PY' ;;
import json, sys
path, verb, *rest = sys.argv[1:]
try: groups = json.load(open(path))
except FileNotFoundError: groups = []
session = rest[rest.index("--session") + 1] if "--session" in rest else ""
g = next((g for g in groups if rest and rest[0] in (g["id"], g["name"])), None)
def put(target):
    for x in groups:
        if x is not target and x["conductor"] == session: x["conductor"] = ""
        x["sessions"] = [i for i in x["sessions"] if i != session]
    if target: target["sessions"].append(session)
if verb == "list": print(json.dumps(groups)); sys.exit()
if verb == "new":
    lead = rest[2] if len(rest) > 2 else ""
    g = {{"id": "g_%08x" % (len(groups) + 1), "name": rest[0], "conductor": lead, "sessions": [lead] if lead else []}}
    groups.append(g)
elif verb == "rename": g["name"] = rest[1]
elif verb == "conductor":
    if session: put(g)
    g["conductor"] = session
elif verb == "join": put(g)
elif verb == "leave": put(None)
elif verb == "rm":
    if g["sessions"] and "--force" not in rest: print("sessions left: pass --force", file=sys.stderr); sys.exit(1)
    groups.remove(g)
json.dump(groups, open(path, "w"))
print(g["id"] if g else session)
PY
  ask)
    case "$2" in
      start) cat > {tmp_path}/question.txt; echo 20261207-000000-1 ;;
      show)
        n=$(cat {tmp_path}/ask-shown 2>/dev/null || echo 0); echo $((n+1)) > {tmp_path}/ask-shown
        f={tmp_path}/ask-$n.json; [[ -f $f ]] || f={tmp_path}/ask-last.json; cat "$f" ;;
    esac ;;
  send)
    if [[ "$2" == tower_bbb ]]; then echo "Session is not running: tower_bbb (run 'tower restore tower_bbb' first)" >&2; exit 1; fi
    cat > {tmp_path}/sent.txt; echo "$2" ;;
esac
""")
    script.chmod(script.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(tower_mcp, "TOWER_SH", str(script))
    return SimpleNamespace(dir=tmp_path, log=log)


def test_list_sessions_most_recent_first_with_readable_age(fake_tower):
    rows = tower_mcp.list_sessions()
    assert [r["id"] for r in rows] == ["tower_ccc", "tower_aaa", "tower_bbb"]
    assert rows[1]["last_activity"] == "10 min ago"
    assert rows[1]["attention"] == "needs_reply"
    # busy with only a background shell: not something the user must answer
    assert rows[0]["attention"] == "background" and rows[0]["background_shells"] == 1
    assert "waiting" not in rows[0]
    # an unnamed session falls back to its first prompt
    assert rows[2]["name"] == "音ライブラリ"


def test_list_sessions_reports_the_profile_of_each_session(fake_tower):
    # REQ-012-025: tower list --json carries profile; a row without one is claude.
    data = json.loads((fake_tower.dir / "list.json").read_text())
    next(row for row in data if row["id"] == "tower_aaa")["profile"] = "deepseek"
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    rows = {r["id"]: r for r in tower_mcp.list_sessions()}
    assert rows["tower_aaa"]["profile"] == "deepseek"
    assert rows["tower_bbb"]["profile"] == "claude"


def test_summary_names_a_session_sharing_the_conversation_only_when_there_is_one():
    row = {"id": "tower_x", "state": "active", "shares_conversation_with": "tower_y"}
    assert tower_mcp._summary(row)["shares_conversation_with"] == "tower_y"
    assert "shares_conversation_with" not in tower_mcp._summary({"id": "tower_x", "state": "active"})


def test_list_sessions_passes_state_to_the_cli(fake_tower):
    tower_mcp.list_sessions("dormant")
    assert "list --json --state dormant" in fake_tower.log.read_text()


def test_find_sessions_matches_every_word_across_name_title_dir(fake_tower):
    assert [r["id"] for r in tower_mcp.find_sessions("payments")] == ["tower_aaa"]
    assert [r["id"] for r in tower_mcp.find_sessions("tower cli")] == ["tower_ccc"]
    assert tower_mcp.find_sessions("payments sound") == []


def test_read_session_by_name_has_screen_and_text_messages_only(fake_tower):
    r = tower_mcp.read_session("payments 移行")
    assert r["id"] == "tower_aaa"
    assert r["screen"].strip() == "screen of tower_aaa"
    assert r["messages"] == [
        {"role": "user", "text": "決済の移行を進めて"},
        {"role": "assistant", "text": "テストが 2 件落ちています"},
    ]


def test_read_session_dormant_has_no_screen_and_does_not_capture(fake_tower):
    r = tower_mcp.read_session("bbb")
    assert r["screen"] == ""
    assert "capture" not in fake_tower.log.read_text()


def test_read_session_unknown_is_a_tool_error(fake_tower):
    with pytest.raises(ToolError, match="No session"):
        tower_mcp.read_session("nothing like this")


def test_send_passes_text_on_stdin_untouched(fake_tower):
    text = "/review 先にテストを直して; 終わったら報告"
    r = tower_mcp.send_to_session("tower_aaa", text)
    assert r == {"sent": True, "id": "tower_aaa", "name": "payments 移行"}
    assert (fake_tower.dir / "sent.txt").read_text() == text
    assert "send tower_aaa --text-file -" in fake_tower.log.read_text()
    assert "--force" not in fake_tower.log.read_text()


def test_send_force_is_forwarded(fake_tower):
    tower_mcp.send_to_session("aaa", "1", force=True)
    assert "send tower_aaa --text-file - --force" in fake_tower.log.read_text()


def test_send_cli_refusal_becomes_a_tool_error_with_its_reason(fake_tower):
    with pytest.raises(ToolError, match="tower restore"):
        tower_mcp.send_to_session("tower_bbb", "hello")


# --- the allow-list -----------------------------------------------------------


async def _call_list(monkeypatch, claims):
    import fastmcp.server.dependencies as deps

    token = SimpleNamespace(claims=claims) if claims is not None else None
    monkeypatch.setattr(deps, "get_access_token", lambda: token)
    server = tower_mcp.build(no_auth=True)
    server.add_middleware(tower_mcp.AllowGitHubIds({"20082385"}))
    async with Client(server) as c:
        return await c.call_tool("list_sessions", {})


async def test_allow_list_refuses_a_request_without_a_token(fake_tower, monkeypatch):
    with pytest.raises(Exception, match="not allowed"):
        await _call_list(monkeypatch, None)


async def test_allow_list_refuses_a_token_without_an_id(fake_tower, monkeypatch):
    with pytest.raises(Exception, match="not allowed"):
        await _call_list(monkeypatch, {"login": "tapoh22334"})


async def test_allow_list_refuses_another_github_login(fake_tower, monkeypatch):
    with pytest.raises(Exception, match="not allowed"):
        await _call_list(monkeypatch, {"sub": "999", "login": "tapoh22334"})


async def test_allow_list_hides_the_tool_list_from_others(fake_tower, monkeypatch):
    import fastmcp.server.dependencies as deps

    monkeypatch.setattr(deps, "get_access_token", lambda: SimpleNamespace(claims={"sub": "999", "login": "tapoh22334"}))
    server = tower_mcp.build(no_auth=True)
    server.add_middleware(tower_mcp.AllowGitHubIds({"20082385"}))
    async with Client(server) as c:
        with pytest.raises(Exception, match="not allowed"):
            await c.list_tools()


async def test_allow_list_lets_the_owner_in(fake_tower, monkeypatch):
    result = await _call_list(monkeypatch, {"sub": "20082385", "login": "renamed"})
    assert "tower_aaa" in json.dumps(result.structured_content, ensure_ascii=False)


def test_build_with_auth_installs_the_allow_list_and_claude_only_redirects(monkeypatch):
    monkeypatch.setenv("GITHUB_CLIENT_ID", "id")
    monkeypatch.setenv("GITHUB_CLIENT_SECRET", "secret")
    monkeypatch.setenv("TOWER_MCP_BASE_URL", "https://tower.example/")
    monkeypatch.delenv("TOWER_MCP_ALLOWED_GITHUB_IDS", raising=False)
    server = tower_mcp.build()
    gates = [m for m in server.middleware if isinstance(m, tower_mcp.AllowGitHubIds)]
    assert len(gates) == 1 and gates[0].ids == {"20082385"}
    assert server.auth._allowed_client_redirect_uris == tower_mcp.CLAUDE_REDIRECT_URIS


def test_no_auth_is_refused_on_the_public_port(monkeypatch):
    monkeypatch.setenv("TOWER_MCP_NO_AUTH", "1")
    monkeypatch.delenv("TOWER_MCP_PORT", raising=False)
    with pytest.raises(SystemExit, match="refused"):
        tower_mcp.main()


def test_send_strips_control_characters_but_keeps_lines(fake_tower):
    tower_mcp.send_to_session("aaa", "ok\x1b[201~2\r\nnext\tline\x07")
    assert (fake_tower.dir / "sent.txt").read_text() == "ok[201~2\nnext\tline"


async def test_tools_run_off_the_event_loop(fake_tower):
    server = tower_mcp.build(no_auth=True)
    async with Client(server) as c:
        r = await c.call_tool("find_sessions", {"query": "payments"})
    assert "tower_aaa" in json.dumps(r.structured_content)


# --- restore / start (#159) ------------------------------------------------


def test_restore_named_sessions(fake_tower):
    r = tower_mcp.restore_sessions(["音ライブラリ"])
    assert r["restored"] == [{"id": "tower_bbb", "name": "音ライブラリ"}]
    assert (fake_tower.dir / "restored.txt").read_text().split() == ["tower_bbb"]


def test_restore_all_dormant_asks_the_cli_for_the_dormant_ones(fake_tower):
    tower_mcp.restore_sessions(all_dormant=True)
    assert "list --json --state dormant" in fake_tower.log.read_text()


def test_restore_all_dormant_leaves_the_done_ones_stopped(fake_tower):
    r = tower_mcp.restore_sessions(all_dormant=True)
    assert "tower_bbb" not in (fake_tower.dir / "restored.txt").read_text()
    assert r["done_left_stopped"] == 1


def test_restore_by_id_starts_a_done_one(fake_tower):
    r = tower_mcp.restore_sessions(["tower_bbb"])
    assert "tower_bbb" in (fake_tower.dir / "restored.txt").read_text()
    assert "done_left_stopped" not in r


def test_wait_on_a_stopped_done_session_is_done(fake_tower, monkeypatch):
    monkeypatch.setattr(tower_mcp, "_one", lambda sid: {
        "id": sid, "state": "dormant", "attention": "dormant", "wait": "", "name": "n", "title": "t",
        "dir": "/w", "transcript": "", "last_activity": NOW, "done": True, "done_at": NOW, "summary": "結果: 完了"})
    r = tower_mcp.wait_for_session("tower_bbb", timeout_seconds=5)
    assert r["done"] is True and r["summary"] == "結果: 完了"


def test_held_says_why_a_done_session_still_runs():
    s = {"id": "a", "state": "active", "name": "n", "title": "", "dir": "/w", "done": True, "done_at": NOW,
         "summary": "x", "held": "a background task has not finished"}
    assert tower_mcp._summary(s)["held"] == "a background task has not finished"
    assert "held" not in tower_mcp._summary({**s, "held": ""})


def test_restore_needs_a_target(fake_tower):
    with pytest.raises(ToolError, match="all_dormant"):
        tower_mcp.restore_sessions()


def test_start_session_resolves_a_project_by_session_dir_name(fake_tower, tmp_path, monkeypatch):
    proj = tmp_path / "payments"
    proj.mkdir()
    monkeypatch.setattr(tower_mcp.Path, "home", staticmethod(lambda: tmp_path / "nohome"))
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[0]["dir"] = str(proj)
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    r = tower_mcp.start_session("payments", "テストを直して\x1b")
    assert r == {"started": True, "id": "tower_new", "dir": str(proj), "prompt_delivered": True}
    assert f"open {proj} --no-group --prompt-file - --wait" in fake_tower.log.read_text()
    assert (fake_tower.dir / "prompt.txt").read_text() == "テストを直して"


def test_start_session_without_a_prompt_does_not_wait(fake_tower, tmp_path):
    proj = tmp_path / "p"
    proj.mkdir()
    r = tower_mcp.start_session(str(proj))
    assert r == {"started": True, "id": "tower_new", "dir": str(proj)}
    assert "--wait" not in fake_tower.log.read_text()


def test_start_session_held_at_a_start_up_dialog_says_the_prompt_was_not_sent(fake_tower, tmp_path):
    # #194: Claude stopped at the folder-trust dialog; the caller must learn
    # the prompt did not go in, and that the session needs the user.
    proj = tmp_path / "p"
    proj.mkdir()
    (fake_tower.dir / "open-outcome").write_text("needs_approval\n")
    r = tower_mcp.start_session(str(proj), "hello")
    assert r["started"] is True and r["prompt_delivered"] is False
    assert r["attention"] == "needs_approval"
    assert "trust" in r["note"]


def test_start_session_unconfirmed_prompt_is_not_reported_delivered(fake_tower, tmp_path):
    proj = tmp_path / "p"
    proj.mkdir()
    (fake_tower.dir / "open-outcome").write_text("timeout\n")
    r = tower_mcp.start_session(str(proj), "hello")
    assert r["prompt_delivered"] is False
    assert "read_session" in r["note"]


def test_start_session_unknown_project_is_a_tool_error(fake_tower, tmp_path, monkeypatch):
    monkeypatch.setattr(tower_mcp.Path, "home", staticmethod(lambda: tmp_path / "nohome"))
    with pytest.raises(ToolError, match="No project"):
        tower_mcp.start_session("nothing-here")


def test_start_session_passes_a_profile_only_when_given(fake_tower, tmp_path):
    # REQ-012-025: profile goes to tower open --profile; without it the CLI picks the default.
    proj = tmp_path / "p"
    proj.mkdir()
    tower_mcp.start_session(str(proj), profile="deepseek")
    tower_mcp.start_session(str(proj), "go", profile="deepseek")
    tower_mcp.start_session(str(proj))
    calls = [c for c in fake_tower.log.read_text().splitlines() if c.startswith("open ")]
    assert calls == [
        f"open {proj} --no-group --profile deepseek",
        f"open {proj} --no-group --profile deepseek --prompt-file - --wait",
        f"open {proj} --no-group",
    ]


def test_start_session_strips_control_characters_from_the_profile(fake_tower, tmp_path):
    # REQ-012-025: control characters are removed; a profile left empty is not passed.
    proj = tmp_path / "p"
    proj.mkdir()
    tower_mcp.start_session(str(proj), profile=" deepseek\x1b ")
    tower_mcp.start_session(str(proj), profile="\x1b ")
    calls = [c for c in fake_tower.log.read_text().splitlines() if c.startswith("open ")]
    assert calls == [
        f"open {proj} --no-group --profile deepseek",
        f"open {proj} --no-group",
    ]


def test_instructions_say_which_attention_values_need_the_user():
    text = tower_mcp.INSTRUCTIONS + (tower_mcp.list_sessions.__doc__ or "")
    for value in ("working", "background", "needs_reply", "needs_approval", "dormant", "broken"):
        assert value in text
    assert "Only needs_reply and needs_approval need the user" in tower_mcp.INSTRUCTIONS


# --- wait_for_session -----------------------------------------------------------


@pytest.fixture
def polls(fake_tower, monkeypatch):
    """wait_for_session against a scripted series of attention values, with no real sleeping."""
    clock = {"t": 0.0}
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: clock.__setitem__("t", clock["t"] + s))
    monkeypatch.setattr(tower_mcp, "_clock", lambda: clock["t"])
    base = json.loads((fake_tower.dir / "list.json").read_text())[0]

    def script(*attentions, last_role="assistant"):
        series = iter(attentions)
        seen = []

        def one(sid):
            try:
                seen.append(next(series))
            except StopIteration:
                pass
            row = dict(base, attention=seen[-1])
            if last_role == "user":
                t = fake_tower.dir / "pending.jsonl"
                t.write_text(json.dumps({"type": "user", "message": {"content": "続けて"}}) + "\n")
                row["transcript"] = str(t)
            return row

        monkeypatch.setattr(tower_mcp, "_one", one)
        return seen

    script.clock = clock
    return script


def test_wait_returns_once_the_session_needs_the_user(polls):
    seen = polls("working", "working", "background", "needs_reply")
    r = tower_mcp.wait_for_session("tower_aaa", timeout_seconds=60)
    assert r["done"] is True and r["attention"] == "needs_reply"
    assert seen == ["working", "working", "background", "needs_reply"]
    assert r["screen"] == "screen of tower_aaa\n"
    assert r["messages"][-1]["text"] == "テストが 2 件落ちています"


def test_wait_stops_at_a_permission_prompt(polls):
    polls("working", "needs_approval")
    r = tower_mcp.wait_for_session("tower_aaa", timeout_seconds=60)
    assert r["done"] is True and r["attention"] == "needs_approval"


def test_wait_times_out_with_still_working_so_the_caller_calls_again(polls):
    polls("working")
    r = tower_mcp.wait_for_session("tower_aaa", timeout_seconds=20)
    assert r["done"] is False and r["attention"] == "working"
    assert "again" in r["note"]
    assert polls.clock["t"] <= 20 + tower_mcp.WAIT_POLL


def test_wait_does_not_take_needs_reply_before_claude_answered_the_message(polls):
    # the message was just sent: the screen is idle for a moment before the turn starts
    polls("needs_reply", last_role="user")
    r = tower_mcp.wait_for_session("tower_aaa", timeout_seconds=15)
    assert r["done"] is False


def test_wait_on_a_dormant_session_returns_at_once(polls):
    seen = polls("dormant")
    r = tower_mcp.wait_for_session("tower_aaa", timeout_seconds=60)
    assert r["done"] is False and r["attention"] == "dormant"
    assert len(seen) == 1 and "not running" in r["note"]


def test_wait_asks_the_cli_for_one_session_by_id(fake_tower, monkeypatch):
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: None)
    tower_mcp.wait_for_session("aaa", timeout_seconds=5)
    assert "list --json --id tower_aaa" in fake_tower.log.read_text()


def test_wait_is_a_registered_tool():
    assert tower_mcp.wait_for_session in tower_mcp.TOOLS
    assert "wait_for_session" in tower_mcp.INSTRUCTIONS


# --- redirect URIs (#180) ---------------------------------------------------
# fastmcp stores whatever redirect_uris a DCR client sends and, at /authorize,
# accepts any URI the client registered itself, so allowed_client_redirect_uris
# alone does not keep a token from going to an attacker's site.

EVIL = "https://attacker.example/cb"


@pytest.fixture
def oauth_app(monkeypatch, tmp_path):
    import fastmcp

    monkeypatch.setenv("GITHUB_CLIENT_ID", "id")
    monkeypatch.setenv("GITHUB_CLIENT_SECRET", "secret")
    monkeypatch.setenv("TOWER_MCP_BASE_URL", "https://tower.example")
    monkeypatch.setattr(fastmcp.settings, "home", tmp_path)
    return tower_mcp.build()


async def _register(server, redirect_uris):
    import httpx

    app = server.http_app()
    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="https://tower.example") as http:
            return await http.post(
                "/register",
                json={"redirect_uris": redirect_uris, "token_endpoint_auth_method": "none", "client_name": "Claude"},
            )


async def _authorize(server, client_id, redirect_uri):
    import httpx

    app = server.http_app()
    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="https://tower.example") as http:
            return await http.get(
                "/authorize",
                params={
                    "response_type": "code", "client_id": client_id, "redirect_uri": redirect_uri,
                    "code_challenge": "x" * 43, "code_challenge_method": "S256", "state": "s",
                },
            )


async def test_registering_a_foreign_redirect_uri_is_refused(oauth_app):
    r = await _register(oauth_app, [EVIL])
    assert r.status_code == 400, r.text
    assert r.json()["error"] == "invalid_redirect_uri"


async def test_registering_claude_alongside_a_foreign_uri_is_refused(oauth_app):
    r = await _register(oauth_app, [tower_mcp.CLAUDE_REDIRECT_URIS[0], EVIL])
    assert r.status_code == 400, r.text


async def test_claude_registers_and_authorizes_as_before(oauth_app):
    r = await _register(oauth_app, [tower_mcp.CLAUDE_REDIRECT_URIS[0]])
    assert r.status_code == 201, r.text
    a = await _authorize(oauth_app, r.json()["client_id"], tower_mcp.CLAUDE_REDIRECT_URIS[0])
    assert a.status_code == 302 and "/consent" in a.headers["location"], a.text


async def test_authorize_with_an_unlisted_redirect_uri_is_refused(oauth_app):
    r = await _register(oauth_app, [tower_mcp.CLAUDE_REDIRECT_URIS[0]])
    a = await _authorize(oauth_app, r.json()["client_id"], EVIL)
    assert a.status_code == 400, a.text


async def test_a_foreign_client_stored_before_the_fix_cannot_authorize(oauth_app):
    from mcp.shared.auth import OAuthClientInformationFull
    from fastmcp.server.auth.oauth_proxy import OAuthProxy
    from pydantic import AnyUrl

    # Registered through the unpatched proxy, as an attacker could have done.
    await OAuthProxy.register_client(
        oauth_app.auth, OAuthClientInformationFull(client_id="old-evil", redirect_uris=[AnyUrl(EVIL)])
    )
    a = await _authorize(oauth_app, "old-evil", EVIL)
    assert a.status_code == 400, a.text


# --- remove (#182) -----------------------------------------------------------


def _deleted(fake_tower):
    f = fake_tower.dir / "deleted.txt"
    return f.read_text().split() if f.exists() else []


def _set(fake_tower, sid, **fields):
    data = json.loads((fake_tower.dir / "list.json").read_text())
    for s in data:
        if s["id"] == sid:
            s.update(fields)
    (fake_tower.dir / "list.json").write_text(json.dumps(data))


def test_remove_idle_and_dormant_sessions_through_tower_delete(fake_tower):
    r = tower_mcp.remove_session(["payments 移行", "bbb"])
    assert r["removed"] == [{"id": "tower_aaa", "name": "payments 移行"}, {"id": "tower_bbb", "name": "音ライブラリ"}]
    assert _deleted(fake_tower) == ["tower_aaa", "tower_bbb"]
    log = fake_tower.log.read_text()
    assert "delete tower_aaa --force" in log and "delete tower_bbb --force" in log


def test_remove_a_broken_session(fake_tower):
    _set(fake_tower, "tower_bbb", state="dead", attention="broken")
    tower_mcp.remove_session(["tower_bbb"])
    assert _deleted(fake_tower) == ["tower_bbb"]


@pytest.mark.parametrize("attention", ["working", "background", "needs_approval"])
def test_remove_refuses_a_session_at_work_and_removes_nothing(fake_tower, attention):
    _set(fake_tower, "tower_ccc", attention=attention)
    with pytest.raises(ToolError, match=f"tower CLI 拡張 \\({attention}\\)"):
        tower_mcp.remove_session(["tower_aaa", "tower_ccc"])
    assert _deleted(fake_tower) == []


def test_remove_force_stops_a_session_at_work(fake_tower):
    _set(fake_tower, "tower_aaa", attention="working")
    tower_mcp.remove_session(["tower_aaa"], force=True)
    assert _deleted(fake_tower) == ["tower_aaa"]


def test_remove_failure_midway_says_what_was_already_removed(fake_tower):
    with pytest.raises(ToolError, match=r"does not exist.*already removed: payments 移行"):
        tower_mcp.remove_session(["tower_aaa", "tower_ccc"], force=True)
    assert _deleted(fake_tower) == ["tower_aaa"]


def test_remove_refuses_a_session_whose_attention_is_unknown(fake_tower):
    _set(fake_tower, "tower_aaa", attention="")
    with pytest.raises(ToolError, match="payments 移行"):
        tower_mcp.remove_session(["tower_aaa"])
    assert _deleted(fake_tower) == []


def test_remove_needs_a_target(fake_tower):
    with pytest.raises(ToolError, match="sessions"):
        tower_mcp.remove_session([])


def test_remove_session_is_a_registered_tool_named_in_the_instructions():
    assert tower_mcp.remove_session in tower_mcp.TOOLS
    assert "remove_session" in tower_mcp.INSTRUCTIONS


def test_remove_lists_once_for_every_name(fake_tower):
    tower_mcp.remove_session(["payments 移行", "音ライブラリ"])
    full = [l for l in fake_tower.log.read_text().splitlines() if l == "list --json"]
    assert len(full) == 1


def test_remove_refuses_a_session_just_sent_a_message(fake_tower, tmp_path):
    t = tmp_path / "pending.jsonl"
    t.write_text(json.dumps({"type": "user", "message": {"content": "次のタスクを進めて"}}) + "\n")
    _set(fake_tower, "tower_aaa", transcript=str(t))
    with pytest.raises(ToolError, match="just sent"):
        tower_mcp.remove_session(["tower_aaa"])
    assert _deleted(fake_tower) == []


def test_remove_rechecks_each_session_just_before_deleting_it(fake_tower, monkeypatch):
    real_one = tower_mcp._one

    def started_a_turn(sid):
        s = real_one(sid)
        return {**s, "attention": "working"} if sid == "tower_bbb" else s

    monkeypatch.setattr(tower_mcp, "_one", started_a_turn)
    with pytest.raises(ToolError, match=r"音ライブラリ \(working\).*Already removed: payments 移行"):
        tower_mcp.remove_session(["tower_aaa", "tower_bbb"])
    assert _deleted(fake_tower) == ["tower_aaa"]


def test_remove_refuses_an_external_session_and_force_only_unlists_it(fake_tower):
    _set(fake_tower, "tower_aaa", state="external")
    with pytest.raises(ToolError, match="running outside Tower"):
        tower_mcp.remove_session(["tower_aaa"])
    r = tower_mcp.remove_session(["tower_aaa"], force=True)
    assert "keeps running" in r["removed"][0]["note"]


# --- read_sessions and the compaction summary (#184) -------------------------


def _write_transcript(path, entries):
    path.write_text("\n".join(json.dumps(e) for e in entries) + "\n")
    return str(path)


def _user(text, **extra):
    return {"type": "user", "message": {"role": "user", "content": text}, **extra}


def _assistant(*blocks):
    return {"type": "assistant", "message": {"content": [
        b if isinstance(b, dict) else {"type": "text", "text": b} for b in blocks]}}


SUMMARY = "This session is being continued from a previous conversation that ran out of context."


@pytest.fixture
def compacted(fake_tower):
    """tower_aaa's transcript ends with a compaction summary after its last reply."""
    rows = json.loads((fake_tower.dir / "list.json").read_text())
    _write_transcript(Path(rows[0]["transcript"]), [
        _user("決済の移行を進めて"),
        _assistant("調べます"),
        _assistant({"type": "tool_use", "name": "Bash", "input": {}}),
        _user([{"type": "tool_result", "content": "x"}]),
        _assistant("テストが 2 件落ちています"),
        _assistant("どちらから直しますか?"),
        _user(SUMMARY, isCompactSummary=True, isVisibleInTranscriptOnly=True),
    ])
    return fake_tower


def test_read_session_by_id_does_not_list_every_session(fake_tower):
    tower_mcp.read_session("tower_aaa")
    calls = fake_tower.log.read_text().splitlines()
    assert "list --json --id tower_aaa" in calls
    assert "list --json" not in calls


def test_send_by_id_does_not_list_every_session(fake_tower):
    tower_mcp.send_to_session("aaa", "続けて")
    assert "list --json" not in fake_tower.log.read_text().splitlines()


def test_read_session_skips_the_compaction_summary(compacted):
    r = tower_mcp.read_session("tower_aaa")
    assert SUMMARY not in json.dumps(r["messages"], ensure_ascii=False)
    assert r["messages"][-1] == {"role": "assistant", "text": "どちらから直しますか?"}


def test_wait_is_not_stuck_on_a_compaction_summary(compacted):
    rows = json.loads((compacted.dir / "list.json").read_text())
    assert not tower_mcp._reply_pending(rows[0])


def test_read_sessions_by_ids_returns_the_last_reply_of_each(compacted):
    r = tower_mcp.read_sessions(sessions=["tower_aaa", "bbb"])
    by_id = {s["id"]: s for s in r["sessions"]}
    assert [s["id"] for s in r["sessions"]] == ["tower_aaa", "tower_bbb"]
    a = by_id["tower_aaa"]
    assert a["name"] == "payments 移行" and a["state"] == "active" and a["attention"] == "needs_reply"
    # the whole last turn's text, not the summary, not the text before the last prompt
    assert a["last_reply"] == "調べます\n\nテストが 2 件落ちています\n\nどちらから直しますか?"
    assert a["truncated"] is False
    assert by_id["tower_bbb"]["last_reply"] == ""
    assert r["errors"] == []
    calls = compacted.log.read_text().splitlines()
    assert "list --json" not in calls and "capture" not in " ".join(calls)


def test_read_sessions_keeps_the_end_of_a_long_reply(compacted):
    rows = json.loads((compacted.dir / "list.json").read_text())
    _write_transcript(Path(rows[0]["transcript"]), [
        _user("決済の移行を進めて"), _assistant("経過" * 300), _assistant("どちらから直しますか?")])
    r = tower_mcp.read_sessions(sessions=["tower_aaa"], max_chars=100)
    a = r["sessions"][0]
    assert a["truncated"] is True
    assert a["last_reply"].endswith("どちらから直しますか?")
    assert a["last_reply"].startswith("…")
    assert len(a["last_reply"]) <= 101


def test_read_sessions_by_attention_lists_once(compacted):
    r = tower_mcp.read_sessions(attention=["needs_reply"])
    assert [s["id"] for s in r["sessions"]] == ["tower_aaa"]
    calls = compacted.log.read_text().splitlines()
    assert calls == ["list --json"]


def test_read_sessions_by_attention_counts_dormant_without_an_attention_field(fake_tower):
    r = tower_mcp.read_sessions(attention=["dormant"])
    assert [s["id"] for s in r["sessions"]] == ["tower_bbb"]


def test_read_sessions_unknown_one_is_an_error_entry_not_a_failure(fake_tower):
    r = tower_mcp.read_sessions(sessions=["tower_aaa", "tower_zzz"])
    assert [s["id"] for s in r["sessions"]] == ["tower_aaa"]
    assert r["errors"] == [{"session": "tower_zzz", "error": "No session 'tower_zzz'. Use find_sessions or list_sessions to get the id"}]


def test_read_sessions_by_name_lists_once(fake_tower):
    r = tower_mcp.read_sessions(sessions=["payments 移行", "tower CLI 拡張"])
    assert [s["id"] for s in r["sessions"]] == ["tower_aaa", "tower_ccc"]
    assert fake_tower.log.read_text().splitlines().count("list --json") == 1


def test_read_sessions_needs_exactly_one_selector(fake_tower):
    with pytest.raises(ToolError):
        tower_mcp.read_sessions()
    with pytest.raises(ToolError):
        tower_mcp.read_sessions(sessions=["aaa"], attention=["needs_reply"])
    with pytest.raises(ToolError, match="Unknown attention"):
        tower_mcp.read_sessions(attention=["sleepy"])


def test_last_reply_reads_a_big_transcript_from_the_end(tmp_path):
    t = _write_transcript(tmp_path / "big.jsonl",
                          [_user("x" * 200), _assistant("y" * 200)] * 3000 + [_user("最後の依頼"), _assistant("最後の答え")])
    assert tower_mcp._last_reply(t, 1500) == ("最後の答え", False)


def test_read_sessions_is_a_registered_tool():
    assert tower_mcp.read_sessions in tower_mcp.TOOLS
    assert "read_sessions" in tower_mcp.INSTRUCTIONS


def test_last_reply_says_truncated_when_earlier_text_of_the_turn_was_left_out(tmp_path):
    t = _write_transcript(tmp_path / "t.jsonl", [_user("q"), _assistant("EARLY"), _assistant("x" * 99)])
    reply, cut = tower_mcp._last_reply(t, 100)
    assert cut is True and reply.startswith("…") and reply.endswith("x" * 99) and len(reply) <= 101
    t = _write_transcript(tmp_path / "t2.jsonl", [_user("q"), _assistant("EARLY"), _assistant("x" * 100)])
    assert tower_mcp._last_reply(t, 100) == ("…" + "x" * 100, True)


def test_last_reply_stops_at_a_prompt_without_text(tmp_path):
    t = _write_transcript(tmp_path / "t.jsonl", [
        _user("first"), _assistant("reply to first"),
        _user([{"type": "image", "source": {}}]), _assistant("reply to image")])
    assert tower_mcp._last_reply(t, 1500) == ("reply to image", False)


def test_last_reply_is_not_cut_by_a_notification_during_the_turn(tmp_path):
    t = _write_transcript(tmp_path / "t.jsonl", [
        _user("調べて"), _assistant("始めます"),
        _user("<task-notification>done</task-notification>"), _assistant("終わりました")])
    assert tower_mcp._last_reply(t, 1500) == ("始めます\n\n終わりました", False)


def test_last_reply_passes_over_a_message_not_answered_yet(tmp_path):
    t = _write_transcript(tmp_path / "t.jsonl", [_user("q"), _assistant("a"), _user("次へ")])
    assert tower_mcp._last_reply(t, 1500) == ("a", False)


def test_read_sessions_with_only_blank_ids_is_an_error(fake_tower):
    with pytest.raises(ToolError, match="empty"):
        tower_mcp.read_sessions(sessions=["  "])


# --- done (#186) ----------------------------------------------------------------


def test_list_sessions_says_which_are_done_with_the_summary(fake_tower):
    rows = {r["id"]: r for r in tower_mcp.list_sessions()}
    assert rows["tower_bbb"]["done"] is True
    assert rows["tower_bbb"]["summary"] == "目的: 音を揃える\n結果: 完了"
    assert rows["tower_bbb"]["done_at"] == "2 min ago"
    assert rows["tower_aaa"]["done"] is False
    assert "summary" not in rows["tower_aaa"]


def test_list_sessions_done_only(fake_tower):
    assert [r["id"] for r in tower_mcp.list_sessions(done=True)] == ["tower_bbb"]


def test_read_sessions_carries_done_and_summary(fake_tower):
    r = tower_mcp.read_sessions(sessions=["tower_bbb", "tower_aaa"])
    by = {s["id"]: s for s in r["sessions"]}
    assert by["tower_bbb"]["done"] is True and by["tower_bbb"]["summary"].startswith("目的")
    assert by["tower_aaa"]["done"] is False


def test_read_session_carries_the_summary(fake_tower):
    r = tower_mcp.read_session("tower_bbb")
    assert r["done"] is True and "音を揃える" in r["summary"]


def test_mark_session_done_hands_the_summary_to_tower_done(fake_tower):
    r = tower_mcp.mark_session_done("payments 移行", "目的: x\nやったこと: y\n結果: z")
    assert r == {"done": True, "id": "tower_aaa", "name": "payments 移行"}
    assert (fake_tower.dir / "done.txt").read_text() == "目的: x\nやったこと: y\n結果: z"
    assert "done --session tower_aaa --summary-file -" in fake_tower.log.read_text()


def test_mark_session_done_refuses_an_empty_summary(fake_tower):
    with pytest.raises(ToolError):
        tower_mcp.mark_session_done("tower_aaa", "  ")
    assert not (fake_tower.dir / "done.txt").exists()


def test_mark_session_done_clear_takes_the_mark_off(fake_tower):
    r = tower_mcp.mark_session_done("tower_bbb", clear=True)
    assert r["done"] is False
    assert (fake_tower.dir / "cleared.txt").exists()


def test_mark_session_done_is_a_tool_and_explained(fake_tower):
    assert tower_mcp.mark_session_done in tower_mcp.TOOLS
    assert "mark_session_done" in tower_mcp.INSTRUCTIONS and "summary" in tower_mcp.INSTRUCTIONS


# --- read_session's per-message limit (#192) --------------------------------

def test_read_session_returns_a_long_report_whole_up_to_5000_chars(fake_tower):
    # A completion report read by voice was cut at 1,500 chars, losing the
    # items that needed the user at its end.
    report = "報告" * 1000 + "要判断: A を残すか"  # 2,000 + 10 chars
    _write_transcript(fake_tower.dir / "t.jsonl", [_user("進めて"), _assistant(report)])
    r = tower_mcp.read_session("tower_aaa")
    assert r["messages"][-1] == {"role": "assistant", "text": report}


def test_read_session_cuts_a_message_over_5000_chars(fake_tower):
    _write_transcript(fake_tower.dir / "t.jsonl", [_user("進めて"), _assistant("x" * 5001)])
    text = tower_mcp.read_session("tower_aaa")["messages"][-1]["text"]
    assert text == "x" * 5000 + " …"


def _ask_run(state, answer=None, denied=(), session=None):
    return json.dumps({"id": "20261207-000000-1", "state": state, "dir": "/w/payments", "question": "q",
                       "answer": answer, "denied": list(denied), "started": 1, "finished": None,
                       "timeout_seconds": 300, "elapsed_seconds": 4, "session_id": session})


def test_ask_project_returns_the_answer_when_it_comes_in_time(fake_tower, tmp_path, monkeypatch):
    # 008 / REQ-008-008: a project name resolves like start_session's, the
    # question goes on stdin untouched, and an answer in time comes back.
    proj = tmp_path / "payments"
    proj.mkdir()
    monkeypatch.setattr(tower_mcp.Path, "home", staticmethod(lambda: tmp_path / "nohome"))
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[0]["dir"] = str(proj)
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: None)
    (fake_tower.dir / "ask-0.json").write_text(_ask_run("running"))
    (fake_tower.dir / "ask-last.json").write_text(_ask_run("ok", "答えは 42", ["Bash: touch x"], "dc81abc6-40c1"))
    r = tower_mcp.ask_project("payments", "設定は\nどこ?", timeout_seconds=5000)
    assert r["done"] is True and r["state"] == "ok"
    assert r["answer"] == "答えは 42" and r["denied"] == ["Bash: touch x"]
    assert r["session_id"] == "dc81abc6-40c1"
    assert f"ask start {proj} --timeout 900 --question-file -" in fake_tower.log.read_text()
    assert (fake_tower.dir / "question.txt").read_text() == "設定は\nどこ?"


def test_ask_project_hands_back_an_id_and_wait_for_ask_finishes_it(fake_tower, tmp_path, monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(tower_mcp, "_clock", lambda: clock[0])
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: clock.__setitem__(0, clock[0] + s))
    for n in range(3):
        (fake_tower.dir / f"ask-{n}.json").write_text(_ask_run("running"))
    (fake_tower.dir / "ask-last.json").write_text(_ask_run("timeout", "途中まで"))
    r = tower_mcp.ask_project(str(tmp_path), "q", wait_seconds=5)
    assert r["done"] is False and r["id"] == "20261207-000000-1"
    assert "answer" not in r and "wait_for_ask" in r["note"]
    r = tower_mcp.wait_for_ask(r["id"], timeout_seconds=60)
    assert r["done"] is True and r["state"] == "timeout" and r["answer"] == "途中まで"
    assert "session_id" not in r


def test_ask_project_refuses_an_empty_question(fake_tower, tmp_path):
    with pytest.raises(ToolError):
        tower_mcp.ask_project(str(tmp_path), "  ")
    assert "ask start" not in fake_tower.log.read_text() if fake_tower.log.exists() else True


def test_ask_project_passes_a_profile_only_when_given(fake_tower, tmp_path, monkeypatch):
    # REQ-012-025: profile goes to tower ask start --profile; without it the CLI picks the default.
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: None)
    (fake_tower.dir / "ask-last.json").write_text(_ask_run("ok", "a"))
    tower_mcp.ask_project(str(tmp_path), "q", profile="deepseek")
    tower_mcp.ask_project(str(tmp_path), "q")
    calls = [c for c in fake_tower.log.read_text().splitlines() if c.startswith("ask start ")]
    assert calls == [
        f"ask start {tmp_path} --timeout 300 --question-file - --profile deepseek",
        f"ask start {tmp_path} --timeout 300 --question-file -",
    ]


def test_ask_project_strips_control_characters_from_the_profile(fake_tower, tmp_path, monkeypatch):
    # REQ-012-025: control characters are removed; a profile left empty is not passed.
    monkeypatch.setattr(tower_mcp, "_sleep", lambda s: None)
    (fake_tower.dir / "ask-last.json").write_text(_ask_run("ok", "a"))
    tower_mcp.ask_project(str(tmp_path), "q", profile=" deepseek\x1b ")
    tower_mcp.ask_project(str(tmp_path), "q", profile="\x1b ")
    calls = [c for c in fake_tower.log.read_text().splitlines() if c.startswith("ask start ")]
    assert calls == [
        f"ask start {tmp_path} --timeout 300 --question-file - --profile deepseek",
        f"ask start {tmp_path} --timeout 300 --question-file -",
    ]


def test_ask_tools_are_registered():
    names = {fn.__name__ for fn in tower_mcp.TOOLS}
    assert {"ask_project", "wait_for_ask"} <= names


async def test_start_and_ask_tools_offer_a_profile():
    # REQ-012-025: a client sees profile as an optional string argument of both tools.
    server = tower_mcp.build(no_auth=True)
    async with Client(server) as c:
        tools = {t.name: t for t in await c.list_tools()}
    for name in ("start_session", "ask_project"):
        props = tools[name].inputSchema["properties"]
        assert "profile" in props and props["profile"]["type"] == "string"
        assert "profile" not in tools[name].inputSchema.get("required", [])


# --- list_projects (010-mcp-list-projects, #235) ---------------------------


def _projects_fixture(fake_tower, tmp_path, monkeypatch):
    """~/working/{payments,sound}, a registered project outside it, and sessions in two of them."""
    home = tmp_path / "home"
    working = home / "working"
    for name in ("payments", "sound"):
        (working / name).mkdir(parents=True)
    infra = tmp_path / "srv" / "monitoring"
    infra.mkdir(parents=True)
    monkeypatch.setattr(tower_mcp.Path, "home", staticmethod(lambda: home))
    projects = [
        {"name": "monitoring", "dir": str(infra), "registered": True, "sessions": ["tower_ccc"]},
        {"name": "payments", "dir": str(working / "payments"), "registered": True, "sessions": ["tower_aaa", "tower_bbb"]},
        {"name": "sound", "dir": str(working / "sound"), "registered": False, "sessions": []},
    ]
    (fake_tower.dir / "projects.json").write_text(json.dumps(projects))
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[0]["dir"] = str(working / "payments")            # 600 s ago
    data[1]["dir"] = str(working / "payments-wt")         # 3 days ago, a worktree of payments
    data[2]["dir"] = str(infra)                           # 5 s ago
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    return SimpleNamespace(working=working, infra=infra)


def test_list_projects_returns_fields_in_recent_order(fake_tower, tmp_path, monkeypatch):
    # REQ-010-005: every listed project with its fields; the latest session activity first,
    # then projects without sessions by name.
    f = _projects_fixture(fake_tower, tmp_path, monkeypatch)
    r = tower_mcp.list_projects()
    assert [p["name"] for p in r] == ["monitoring", "payments", "sound"]
    assert r[0] == {"name": "monitoring", "project": "monitoring", "dir": str(f.infra), "registered": True,
                    "sessions": 1, "last_activity": "just now"}
    assert r[1]["sessions"] == 2 and r[1]["last_activity"] == "10 min ago"
    assert r[2] == {"name": "sound", "project": "sound", "dir": str(f.working / "sound"), "registered": False,
                    "sessions": 0, "last_activity": ""}
    assert "project list --json" in fake_tower.log.read_text()


def test_list_projects_query_filters(fake_tower, tmp_path, monkeypatch):
    # REQ-010-006: every word in the name or the path, any case, in any order.
    _projects_fixture(fake_tower, tmp_path, monkeypatch)
    assert [p["name"] for p in tower_mcp.list_projects("PAY")] == ["payments"]
    assert [p["name"] for p in tower_mcp.list_projects("monitoring srv")] == ["monitoring"]
    assert tower_mcp.list_projects("payments srv") == []
    assert [p["name"] for p in tower_mcp.list_projects("srv")] == ["monitoring"]
    assert tower_mcp.list_projects("nothing") == []


def test_list_projects_project_round_trips_through_start_session(fake_tower, tmp_path, monkeypatch):
    # REQ-010-007: each "project" value starts a session in that project's dir.
    _projects_fixture(fake_tower, tmp_path, monkeypatch)
    for p in tower_mcp.list_projects():
        assert tower_mcp.start_session(p["project"])["dir"] == p["dir"]


def test_list_projects_gives_the_path_when_the_name_is_ambiguous(fake_tower, tmp_path, monkeypatch):
    # REQ-010-007: two registered projects share a name outside ~/working.
    f = _projects_fixture(fake_tower, tmp_path, monkeypatch)
    other = tmp_path / "elsewhere" / "monitoring"
    other.mkdir(parents=True)
    projects = json.loads((fake_tower.dir / "projects.json").read_text())
    projects.append({"name": "monitoring", "dir": str(other), "registered": True})
    (fake_tower.dir / "projects.json").write_text(json.dumps(projects))
    got = {p["dir"]: p["project"] for p in tower_mcp.list_projects("monitoring")}
    assert got == {str(f.infra): str(f.infra), str(other): str(other)}


def test_start_session_resolves_a_registered_project_name(fake_tower, tmp_path, monkeypatch):
    # REQ-010-008: a registered project outside ~/working with no session there starts by name;
    # two with the same name is an error that names both.
    f = _projects_fixture(fake_tower, tmp_path, monkeypatch)
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[2]["dir"] = "/w/claude-tower"
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    assert tower_mcp.start_session("monitoring")["dir"] == str(f.infra)
    other = tmp_path / "elsewhere" / "monitoring"
    other.mkdir(parents=True)
    projects = json.loads((fake_tower.dir / "projects.json").read_text())
    projects.append({"name": "monitoring", "dir": str(other), "registered": True})
    (fake_tower.dir / "projects.json").write_text(json.dumps(projects))
    with pytest.raises(ToolError, match="Several projects"):
        tower_mcp.start_session("monitoring")


def test_a_session_folder_of_the_same_name_does_not_shadow_a_listed_project(fake_tower, tmp_path, monkeypatch):
    # REQ-010-008: a session in some other folder named "monitoring" leaves the listed project unique.
    f = _projects_fixture(fake_tower, tmp_path, monkeypatch)
    stray = tmp_path / "repo" / "monitoring"
    stray.mkdir(parents=True)
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[2]["dir"] = str(stray)
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    assert tower_mcp.start_session("monitoring")["dir"] == str(f.infra)
    assert tower_mcp.list_projects("monitoring")[0]["project"] == "monitoring"


def test_list_projects_is_documented():
    # REQ-010-009: the connector's instructions and the tower skill say how to use it.
    assert "list_projects" in tower_mcp.INSTRUCTIONS
    assert tower_mcp.list_projects in tower_mcp.TOOLS
    skill = (Path(tower_mcp.__file__).resolve().parent.parent / "skills" / "tower" / "SKILL.md").read_text()
    assert "list_projects" in skill and "$TOWER project list" in skill


# --- groups (011-groups-conductor, #239) ---------------------------------------


def test_groups_can_be_made_changed_and_removed(fake_tower):
    # REQ-011-025: each tool runs its tower group command and returns the group as it is now.
    g = tower_mcp.create_group("Payments work", conductor="payments 移行")
    assert g["name"] == "Payments work" and g["sessions"] == []
    assert g["conductor"] == {"id": "tower_aaa", "name": "payments 移行", "attention": "needs_reply", "done": False}
    g = tower_mcp.set_session_group("bbb", "Payments work")
    assert [s["id"] for s in g["sessions"]] == ["tower_bbb"] and g["sessions"][0]["done"] is True
    g = tower_mcp.update_group("Payments work", name="Payments", conductor="tower_ccc")
    assert g["name"] == "Payments" and g["conductor"]["id"] == "tower_ccc"
    assert {s["id"] for s in g["sessions"]} == {"tower_aaa", "tower_bbb"}
    assert tower_mcp.list_groups() == [g]
    assert tower_mcp.update_group(g["id"], clear_conductor=True)["conductor"] is None
    assert tower_mcp.set_session_group("tower_aaa")["group"] == ""
    assert "tower_aaa" not in json.dumps(tower_mcp.list_groups())
    with pytest.raises(ToolError, match="--force"):
        tower_mcp.remove_group("Payments")
    assert tower_mcp.remove_group("Payments", force=True)["removed"] is True
    assert tower_mcp.list_groups() == []


def test_start_session_joins_a_group_and_list_sessions_shows_it(fake_tower, tmp_path):
    # REQ-011-025
    gid = tower_mcp.create_group("Payments")["id"]
    proj = tmp_path / "proj"
    proj.mkdir()
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data.append({"id": "tower_new", "state": "active", "group": "Payments", "conductor": False})
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    r = tower_mcp.start_session(str(proj), group="Payments")
    assert r["group"] == "Payments" and "group_note" not in r
    # The stand-in never makes it the conductor: the caller must hear that.
    assert "group_note" in tower_mcp.start_session(str(proj), "go", group=gid, conductor=True)
    assert "group" not in tower_mcp.start_session(str(proj))
    calls = fake_tower.log.read_text()
    assert f"open {proj} --no-group\n" in calls
    assert f"open {proj} --group {gid}\n" in calls
    assert f"open {proj} --group {gid} --conductor --prompt-file - --wait" in calls
    data = json.loads((fake_tower.dir / "list.json").read_text())
    data[0].update(group="Payments", group_id=gid, conductor=True)
    (fake_tower.dir / "list.json").write_text(json.dumps(data))
    rows = {r["id"]: r for r in tower_mcp.list_sessions()}
    assert rows["tower_aaa"]["group"] == "Payments" and rows["tower_aaa"]["conductor"] is True
    assert rows["tower_bbb"]["group"] == "" and rows["tower_bbb"]["conductor"] is False


def test_a_wrong_group_changes_nothing(fake_tower, tmp_path):
    # REQ-011-002 / REQ-011-012 through MCP
    tower_mcp.create_group("Payments")
    for call in (
        lambda: tower_mcp.start_session(str(tmp_path), group="nope"),
        lambda: tower_mcp.start_session(str(tmp_path), conductor=True),
        lambda: tower_mcp.update_group("Payments"),
        lambda: tower_mcp.update_group("Payments", conductor="aaa", clear_conductor=True),
        lambda: tower_mcp.set_session_group("aaa", "nope"),
        lambda: tower_mcp.remove_group("nope"),
    ):
        with pytest.raises(ToolError):
            call()
    calls = fake_tower.log.read_text()
    assert "open " not in calls and "group join" not in calls and "group rm" not in calls


def test_groups_are_documented():
    names = {fn.__name__ for fn in tower_mcp.TOOLS}
    for tool in ("list_groups", "create_group", "update_group", "remove_group", "set_session_group"):
        assert tool in names and tool in tower_mcp.INSTRUCTIONS
