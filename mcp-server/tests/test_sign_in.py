"""A GitHub sign-in must be approved and come back in one browser.

Everything runs in process against a fake GitHub: no port, no network.
"""

import base64
import hashlib
import re
import sys
from contextlib import asynccontextmanager
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import httpx
import pytest
from fastmcp.server.auth import AccessToken

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import tower_mcp  # noqa: E402

BASE = "https://tower.example"
CLAUDE = tower_mcp.CLAUDE_REDIRECT_URIS[0]
VERIFIER = "v" * 50
CHALLENGE = base64.urlsafe_b64encode(hashlib.sha256(VERIFIER.encode()).digest()).decode().rstrip("=")
MCP_HEADERS = {"accept": "application/json, text/event-stream", "content-type": "application/json"}
INITIALIZE = {
    "jsonrpc": "2.0", "id": 0, "method": "initialize",
    "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "x", "version": "1"}},
}


@pytest.fixture
def server(monkeypatch, tmp_path):
    """The real server and OAuth routes; only GitHub's two answers are faked."""
    monkeypatch.setenv("GITHUB_CLIENT_ID", "id")
    monkeypatch.setenv("GITHUB_CLIENT_SECRET", "secret-for-test")
    monkeypatch.setenv("TOWER_MCP_BASE_URL", BASE)
    monkeypatch.delenv("TOWER_MCP_ALLOWED_GITHUB_IDS", raising=False)
    monkeypatch.setattr("fastmcp.settings.home", tmp_path)
    built = tower_mcp.build()

    class FakeGitHub:
        def __init__(self, **_):
            pass

        async def fetch_token(self, **_):
            return {"access_token": "gho_owner", "token_type": "bearer", "scope": "read:user"}

    async def verify(token):
        return AccessToken(token=token, client_id="c", scopes=["read:user"], claims={"sub": tower_mcp.OWNER_GITHUB_ID})

    monkeypatch.setattr("fastmcp.server.auth.oauth_proxy.AsyncOAuth2Client", FakeGitHub)
    monkeypatch.setattr(built.auth._token_validator, "verify_token", verify)
    return built


@asynccontextmanager
async def browsers(server):
    """Someone else's browser and the owner's, on one running server."""
    app = server.http_app()
    async with app.router.lifespan_context(app), Browser(app) as other, Browser(app) as owner:
        yield other, owner


class Browser(httpx.AsyncClient):
    """One browser, with its own cookie jar."""

    def __init__(self, app):
        super().__init__(transport=httpx.ASGITransport(app=app), base_url=BASE)

    async def register(self):
        r = await self.post(
            "/register",
            json={"redirect_uris": [CLAUDE], "client_name": "Claude", "token_endpoint_auth_method": "none"},
        )
        assert r.status_code == 201, r.text
        return r.json()["client_id"]

    async def start(self, client_id, state="s"):
        """Start a sign-in; returns the consent page's URL."""
        r = await self.get("/authorize", params={
            "client_id": client_id, "response_type": "code", "redirect_uri": CLAUDE, "state": state,
            "code_challenge": CHALLENGE, "code_challenge_method": "S256",
        })
        assert r.status_code == 302, r.text
        return r.headers["location"]

    async def open_consent(self, url):
        """Show the consent page; returns its hidden fields."""
        page = await self.get(url)
        fields = dict(re.findall(r'name="(txn_id|csrf_token)" value="([^"]+)"', page.text))
        assert set(fields) == {"txn_id", "csrf_token"}, "no consent page"
        return fields

    async def approve(self, client_id, state="s"):
        """Start a sign-in and approve it; returns the state sent to GitHub."""
        fields = await self.open_consent(await self.start(client_id, state))
        r = await self.post("/consent", data={**fields, "action": "approve"})
        assert r.headers["location"].startswith("https://github.com/login/oauth/authorize"), r.text
        return parse_qs(urlsplit(r.headers["location"]).query)["state"][0]

    async def come_back(self, state, **kwargs):
        return await self.get("/auth/callback", params={"code": "x", "state": state}, **kwargs)


def _refused(r):
    return r.status_code == 403 and "location" not in r.headers


async def test_one_browser_signs_in_and_uses_the_server(server):
    async with browsers(server) as (_, owner):
        client_id = await owner.register()
        back = await owner.come_back(await owner.approve(client_id, "claude-state"))
        assert back.status_code == 302 and back.headers["location"].startswith(CLAUDE), back.text
        q = parse_qs(urlsplit(back.headers["location"]).query)
        assert q["state"] == ["claude-state"]
        token = await owner.post("/token", data={
            "grant_type": "authorization_code", "code": q["code"][0], "redirect_uri": CLAUDE,
            "client_id": client_id, "code_verifier": VERIFIER,
        })
        headers = {**MCP_HEADERS, "authorization": f"Bearer {token.json()['access_token']}"}
        assert (await owner.post("/mcp", json=INITIALIZE, headers=headers)).status_code == 200


async def test_a_sign_in_approved_in_another_browser_cannot_come_back_here(server):
    async with browsers(server) as (other, owner):
        await owner.approve(await owner.register())  # an unfinished sign-in of their own does not help
        state = await other.approve(await other.register())
        assert _refused(await owner.come_back(state))


@pytest.mark.parametrize("opened_here_too", [False, True])
@pytest.mark.parametrize("action", ["approve", "deny"])
async def test_a_consent_form_from_another_browser_is_refused(server, opened_here_too, action):
    async with browsers(server) as (other, owner):
        url = await other.start(await other.register())
        if opened_here_too:
            await owner.open_consent(url)
        fields = await other.open_consent(url)  # the token the other browser knows is the current one
        assert _refused(await owner.post("/consent", data={**fields, "action": action}))
        assert _refused(await owner.come_back(fields["txn_id"]))


async def test_an_earlier_approval_does_not_skip_the_consent_page(server):
    async with browsers(server) as (other, owner):
        client_id = await owner.register()
        await owner.come_back(await owner.approve(client_id))
        url = await other.start(client_id)  # a client id is no secret
        r = await owner.get(url)
        assert r.status_code == 200 and "csrf_token" in r.text


async def test_opening_the_consent_page_is_not_approval(server):
    async with browsers(server) as (_, owner):
        fields = await owner.open_consent(await owner.start(await owner.register()))
        assert _refused(await owner.come_back(fields["txn_id"]))


async def test_cookies_a_sibling_domain_can_set_are_ignored(server):
    """Without the __Host- prefix, any site under the same domain can set a cookie for this one."""
    async with browsers(server) as (other, owner):
        client_id = await other.register()
        fields = await other.open_consent(await other.start(client_id))
        planted = "; ".join(f"{k.replace('__Host-', '__')}={v}" for k, v in other.cookies.items())
        assert planted
        assert _refused(await owner.post("/consent", data={**fields, "action": "approve"}, headers={"cookie": planted}))
        state = await other.approve(client_id)
        planted = "; ".join(f"{k.replace('__Host-', '__')}={v}" for k, v in other.cookies.items())
        assert _refused(await owner.come_back(state, headers={"cookie": planted}))


async def test_a_lookalike_of_the_cookie_name_is_ignored(server):
    """Python strips more kinds of space around a cookie's name than browsers do."""
    async with browsers(server) as (other, owner):
        state = await other.approve(await other.register())
        name = f"__Host-{tower_mcp.SIGN_IN_COOKIE}"
        value = other.cookies[name].encode()
        for space in (b"\xa0", b"\x85"):
            planted = space + name.encode() + b"=" + value
            for cookies in (planted, name.encode() + b"=mine; " + planted):
                assert _refused(await owner.come_back(state, headers=[(b"cookie", cookies)]))


@pytest.mark.parametrize("exact", ["", "="])
async def test_an_empty_cookie_does_not_let_the_plain_name_in(server, exact):
    async with browsers(server) as (other, owner):
        state = await other.approve(await other.register())
        name = f"__Host-{tower_mcp.SIGN_IN_COOKIE}"
        planted = f"{name}{exact}; {name.replace('__Host-', '__')}={other.cookies[name]}"
        assert _refused(await owner.come_back(state, headers={"cookie": planted}))


@pytest.mark.parametrize("query", ["code=x&state={}&error=", "error=&code=x&state={}", "error=bad&error=&code=x&state={}"])
async def test_an_empty_error_does_not_skip_the_check(server, query):
    async with browsers(server) as (other, owner):
        state = await other.approve(await other.register())
        assert _refused(await owner.get("/auth/callback?" + query.format(state)))


async def test_a_refusal_at_github_shows_the_reason_in_any_browser(server):
    async with browsers(server) as (_, owner):
        r = await owner.get("/auth/callback", params={"error": "access_denied", "error_description": "no", "state": "s"})
        assert r.status_code == 400 and "access_denied" in r.text


async def test_denying_once_neither_signs_in_nor_locks_out(server):
    async with browsers(server) as (_, owner):
        client_id = await owner.register()
        fields = await owner.open_consent(await owner.start(client_id))
        r = await owner.post("/consent", data={**fields, "action": "deny"})
        assert r.headers["location"].startswith(CLAUDE) and "error=access_denied" in r.headers["location"]
        assert _refused(await owner.come_back(fields["txn_id"]))
        await owner.open_consent(await owner.start(client_id))  # asked again, not refused for a year
