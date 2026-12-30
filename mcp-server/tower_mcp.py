"""MCP server for claude-tower (#158).

A second interface to Tower next to the Navigator: a remote client such as
the Claude app on a phone can look over every session, read one, and send it
a message or a /skill. Tower's logic stays in the `tower` CLI; every tool
here calls it and reshapes the result, nothing more.

Run:
    uv run tower_mcp.py          # GitHub OAuth, settings from the env
    TOWER_MCP_NO_AUTH=1 TOWER_MCP_PORT=8766 uv run tower_mcp.py
                                 # local testing; refused on the public port

Environment (normally from ~/.config/claude-tower/mcp.env):
    TOWER_MCP_BASE_URL       public https URL, no trailing slash. The
                             claude.ai connector URL must be exactly this plus
                             "/mcp", and the GitHub OAuth App callback exactly
                             this plus "/auth/callback"; any other spelling
                             fails authorization (invalid_target).
    GITHUB_CLIENT_ID / GITHUB_CLIENT_SECRET   the GitHub OAuth App
    TOWER_MCP_ALLOWED_GITHUB_IDS  numeric GitHub user ids allowed in,
                             comma-separated (default: the owner's). Ids, not
                             logins: a login freed by a rename can be taken.
    TOWER_MCP_PORT           listen port on 127.0.0.1 (default 8765, the one
                             the Cloudflare tunnel forwards to)
    TOWER_SH                 tower.sh to call (default: this repo's)

Sending text into a session is the same as typing at a shell that can run
anything. So the server listens on 127.0.0.1 only (the tunnel reaches it
there), refuses every tool listing and call from a GitHub account that is
not allow-listed, hands tokens only to claude.ai's own redirect URIs (any
other client could otherwise ask the owner for a token with one consent
click), and strips control characters from what it types, so a message
cannot end the paste early and press keys of its own.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import time
from pathlib import Path
from typing import Any

import anyio
from fastmcp import FastMCP
from fastmcp.exceptions import ToolError
from fastmcp.server.middleware import Middleware, MiddlewareContext

REPO = Path(__file__).resolve().parent.parent
TOWER_SH = os.environ.get("TOWER_SH", str(REPO / "tmux-plugin" / "scripts" / "tower.sh"))
CLI_TIMEOUT = 60
# A done session is started again before it is sent to, which can take a minute,
# after another send that does the same. Cut short, a text could stay unsent.
SEND_TIMEOUT = 160
PUBLIC_PORT = 8765
OWNER_GITHUB_ID = "20082385"  # tapoh22334
CLAUDE_REDIRECT_URIS = [
    "https://claude.ai/api/mcp/auth_callback",
    "https://claude.com/api/mcp/auth_callback",
]

INSTRUCTIONS = """\
Tower manages the user's Claude Code sessions on their machine.
Each session has an id like tower_<uuid>, a state, and usually a name.

- list_sessions shows every session. Read "attention" to tell whether a
  session needs the user; do not work it out from state or waiting:
    working         Claude is in the middle of a turn
    background      its turn ended but a background shell or agent is still
                    running; Claude usually resumes by itself when it ends
    needs_reply     its turn ended and nothing is running: waiting for the
                    next instruction
    needs_approval  a permission prompt or a multiple-choice question is on
                    its screen
    dormant         not running (restore_sessions brings it back)
    broken          its directory or transcript is gone
  A session with shares_conversation_with runs the same conversation as
  another session: tell the user, since both write one transcript.
  Only needs_reply and needs_approval need the user. A session that is
  "busy" or shows a spinner can still be background, which does not.
- find_sessions narrows by words in the name, first prompt or directory.
  When the user names a session loosely, find it first; if several match,
  read the names back and let the user choose.
- read_session shows the end of a session's screen and its last messages.
- read_sessions reads many sessions in one call: each one's name, state,
  attention and Claude's last reply. Use it instead of read_session one by
  one, e.g. attention=["needs_reply"] for everything waiting for the user.
- restore_sessions starts dormant sessions again (one, several, or all but
  the done ones).
- list_projects shows the projects a session can be started in (the
  Navigator's projects and the directories under ~/working), most recently
  active first; query narrows by words in the name or path. When the user
  names a project loosely or asks which projects there are, call it, read
  the names back, and pass the chosen one's "project" to start_session.
- start_session starts a new session in a project directory, optionally with
  a first prompt. Say which project you resolved before starting it.
  If prompt_delivered is false, the prompt did not go in: with attention
  needs_approval, Claude is waiting at its folder-trust dialog; tell the user.
- send_to_session types a message into a running session and submits it. A
  done session that was stopped is started again for it.
  Text starting with "/" runs that slash command or skill there. Confirm the
  target session and the message with the user before sending.
- remove_session takes sessions off Tower's list (the same as deleting them
  in the Navigator): it stops them and forgets them, but keeps the
  conversation. A session at work (working, background, needs_approval, just
  sent a message, or running outside Tower) is refused unless force=true,
  which stops it. Read the session names back and
  confirm with the user before removing.
- done=true marks a session that finished its work; summary is what it left
  (purpose, what was done, result), done_at when. Tower stops its processes
  soon after, so it is dormant; that is normal and needs nothing. held says
  why one still runs (e.g. a background task has not finished). Done sessions stay listed
  until the user has heard the summary and removes them, like unread mail:
  when the user asks what is finished, use list_sessions(done=true) and read
  each summary aloud, then offer remove_session for the ones they confirm.
  mark_session_done marks a session done with a summary (clear=true takes the
  mark off); sending a session a new message also takes it off, except
  /safe-close, which only closes it.
- A group is a set of sessions working towards one result; it can span
  projects, and a session is in one group at most. Its conductor, when it has
  one, is the session that hands out the work and reads the reports, so for
  work that belongs to a group send the request to the conductor rather than
  to a member. list_groups shows them. start_session with group puts the new
  session in one; without it the session joins none, also when a conductor
  asked for it. create_group, update_group (rename, change the conductor),
  set_session_group and remove_group change them: say what you will change
  first. Tower tells a conductor in one line when a member is marked done.
- wait_for_session waits for a session's reply after send_to_session. It
  returns once the session needs the user, or after timeout_seconds with
  done=false; then call it again (tell the user it is still working).
- ask_project puts one question (or one small change) to a throwaway Claude
  in a project and returns its answer. Use it instead of send_to_session
  when you want something from another project: it does not touch any
  session's conversation and leaves no session in Tower. It may read and
  edit files there; anything else that needs approval is refused, never
  asked. The user has allowed it without confirmation. Its transcript is
  kept like any session's (session_id). When done=false it is still running: call
  wait_for_ask with the id. state is ok, timeout (stopped at its time limit;
  answer holds what it had written) or failed (answer says why).
The user is often speaking, not typing: keep replies short and say session
names, not ids.
"""


# --- the CLI ----------------------------------------------------------------


def _tower(*args: str, stdin: str | None = None, timeout: int = CLI_TIMEOUT) -> str:
    """Run the tower CLI; its stdout on success, ToolError with stderr on failure."""
    try:
        proc = subprocess.run(
            [TOWER_SH, *args],
            input=stdin,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as e:
        raise ToolError(f"tower {args[0]} timed out after {timeout}s") from e
    if proc.returncode != 0:
        msg = _strip_ansi(proc.stderr).strip() or f"exit {proc.returncode}"
        raise ToolError(f"tower {args[0]} failed: {msg}")
    return proc.stdout


def _strip_ansi(text: str) -> str:
    return re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", text)


def _sessions(state: str | None = None) -> list[dict[str, Any]]:
    args = ["list", "--json"]
    if state:
        args += ["--state", state]
    return json.loads(_tower(*args) or "[]")


def _one(session_id: str) -> dict[str, Any]:
    """One session by exact id, without listing every session (half a second, not fifteen)."""
    rows = json.loads(_tower("list", "--json", "--id", session_id) or "[]")
    if not rows:
        raise ToolError(f"No session {session_id!r}")
    return rows[0]


def _ago(epoch: int, now: float | None = None) -> str:
    if not epoch:
        return "unknown"
    secs = int((now or time.time()) - epoch)
    if secs < 60:
        return "just now"
    if secs < 3600:
        return f"{secs // 60} min ago"
    if secs < 86400:
        return f"{secs // 3600} h ago"
    return f"{secs // 86400} days ago"


def _summary(s: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": s["id"],
        "name": s.get("name") or s.get("title") or "",
        "first_prompt": s.get("title", ""),
        "state": s["state"],
        "attention": s.get("attention", ""),
        "background_shells": int(s.get("shells") or 0),
        "background_agents": int(s.get("agents") or 0),
        "dir": s.get("dir", ""),
        "last_activity": _ago(int(s.get("last_activity") or 0)),
        # Another running session on the same conversation (#176): both write
        # one transcript, which the user needs to hear about.
        **({"shares_conversation_with": s["shares_conversation_with"]} if s.get("shares_conversation_with") else {}),
        # Which group the session is in ("" for none) and whether it conducts it (#239).
        "group": s.get("group", ""),
        "conductor": bool(s.get("conductor")),
        # The provider profile the session runs with ("claude" when none, #264).
        "profile": s.get("profile") or "claude",
        **_done(s),
    }


def _done(s: dict[str, Any]) -> dict[str, Any]:
    """done, and for a done session when and its summary (#186)."""
    if not s.get("done"):
        return {"done": False}
    return {"done": True, "done_at": _ago(int(s.get("done_at") or 0)), "summary": s.get("summary", ""),
            # Why its processes have not been stopped yet (#271).
            **({"held": s["held"]} if s.get("held") else {})}


def _resolve(session: str, everything: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    """One session by exact id, bare uuid, or exact name (from everything, when already listed)."""
    if everything is None:
        everything = _sessions()
    want = session.strip()
    for s in everything:
        if want in (s["id"], s["id"].removeprefix("tower_")):
            return s
    named = [s for s in everything if want and want in (s.get("name"), s.get("title"))]
    if len(named) == 1:
        return named[0]
    if named:
        raise ToolError(f"{len(named)} sessions are named {want!r}; pass the id instead")
    raise ToolError(f"No session {want!r}. Use find_sessions or list_sessions to get the id")


def _message_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(
            b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text"
        )
    return ""


def _tail_lines(path: str, block: int = 1 << 16):
    """The lines of a file, last first, read from the end in blocks.

    Transcripts grow to tens of megabytes; read_sessions reads the end of
    dozens of them, and only the end matters.
    """
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        pos = f.tell()
        rest = b""
        while pos > 0:
            step = min(block, pos)
            pos -= step
            f.seek(pos)
            chunk = f.read(step) + rest
            lines = chunk.split(b"\n")
            rest = lines.pop(0)
            for line in reversed(lines):
                if line.strip():
                    yield line.decode("utf-8", errors="replace")
        if rest.strip():
            yield rest.decode("utf-8", errors="replace")


def _entries(transcript: str):
    """Transcript entries, last first; nothing when the file cannot be read."""
    if not transcript:
        return
    try:
        for line in _tail_lines(transcript):
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(entry, dict):
                yield entry
    except OSError:
        return


def _said(entry: dict[str, Any]) -> tuple[str, str] | None:
    """(role, text) of a message someone typed or Claude wrote, or None.

    Not a message: tool calls and results, meta entries, and the summary
    Claude Code writes as a user message when it compacts the context (#184);
    taken for the last message, the summary hid what the session last said.
    """
    if entry.get("type") not in ("user", "assistant") or entry.get("isMeta") or entry.get("isCompactSummary"):
        return None
    text = _message_text((entry.get("message") or {}).get("content")).strip()
    if not text:
        return None
    return entry["type"], text


# Longest message read_session and wait_for_session return (#192). A voice
# client read completion reports cut at 1,500 chars; 5,000 keeps a report whole
# while six messages still stay under 30,000 chars of the caller's context.
MESSAGE_MAX_CHARS = 5000


def _last_messages(transcript: str, count: int, max_chars: int = MESSAGE_MAX_CHARS) -> list[dict[str, str]]:
    """The last `count` user/assistant text messages of a transcript."""
    if count <= 0:
        return []
    out: list[dict[str, str]] = []
    for entry in _entries(transcript):
        said = _said(entry)
        if not said or said[1].startswith("<"):
            continue  # command markup, system reminders
        role, text = said
        if len(text) > max_chars:
            text = text[:max_chars] + " …"
        out.append({"role": role, "text": text})
        if len(out) >= count:
            break
    return list(reversed(out))


# User entries the harness writes, not the user: they do not start a turn.
_NOT_A_PROMPT = ("<task-notification", "<system-reminder")


def _is_prompt(entry: dict[str, Any]) -> bool:
    """A message the user sent: text, a slash command, or an image without words.

    Not a prompt: tool results, meta entries, the compaction summary, and the
    notifications the harness writes as user entries during a turn.
    """
    if entry.get("type") != "user" or entry.get("isMeta") or entry.get("isCompactSummary"):
        return False
    content = (entry.get("message") or {}).get("content")
    if isinstance(content, list):
        if any(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
            return False
        if not content:
            return False
    elif not isinstance(content, str) or not content.strip():
        return False
    return not _message_text(content).lstrip().startswith(_NOT_A_PROMPT)


def _last_reply(transcript: str, max_chars: int) -> tuple[str, bool]:
    """Claude's text since the user's last prompt, and whether any of it was cut.

    A turn's text is spread over several entries between tool calls, so all of
    them are joined. When it is longer than max_chars the end is kept: that is
    where a turn says what it did and what it is waiting for. A prompt sent
    after the reply (not answered yet) is passed over: the reply before it is
    still what the session last said.
    """
    parts: list[str] = []
    size = 0
    cut = False
    for entry in _entries(transcript):
        if _is_prompt(entry):
            if parts:
                break  # the prompt this reply answers
            continue
        said = _said(entry)
        if not said or said[0] != "assistant":
            continue
        if size >= max_chars:
            cut = True  # more of the turn than fits
            break
        parts.append(said[1])
        size += len(said[1]) + (2 if len(parts) > 1 else 0)
    reply = "\n\n".join(reversed(parts))
    if len(reply) > max_chars:
        reply, cut = reply[-max_chars:], True
    return ("…" + reply if cut else reply), cut


# --- tools --------------------------------------------------------------------


def _typeable(text: str) -> str:
    """Text without control characters other than newline and tab.

    An ESC in the text could end tmux's bracketed paste early ("\\x1b[201~")
    and the rest would arrive as keystrokes, answering a prompt that send
    otherwise refuses to type into.
    """
    return re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", "", text.replace("\r\n", "\n"))


def list_sessions(state: str | None = None, done: bool = False) -> list[dict[str, Any]]:
    """Every Tower session, most recently active first.

    attention says whether a session needs the user. Only needs_reply (its turn
    ended, nothing running) and needs_approval (a permission prompt or question is
    on screen) do. working (mid-turn) and background (turn ended, a background
    shell or agent still running) do not; dormant (stopped) and broken (directory
    or transcript gone) are not running.
    state: keep only one state: busy, active, dormant, starting, external, dead or lost.
    done: keep only sessions marked done (finished, with a summary the user has
          not yet confirmed by removing the session).
    """
    rows = _sessions(state)
    if done:
        rows = [s for s in rows if s.get("done")]
    rows.sort(key=lambda s: int(s.get("last_activity") or 0), reverse=True)
    return [_summary(s) for s in rows]


def find_sessions(query: str) -> list[dict[str, Any]]:
    """Sessions whose name, first prompt or directory contains every word of query."""
    words = [w.lower() for w in query.split() if w]
    if not words:
        raise ToolError("query is empty")
    hits = []
    for s in _sessions():
        hay = " ".join(str(s.get(k, "")) for k in ("name", "title", "dir")).lower()
        if all(w in hay for w in words):
            hits.append(s)
    hits.sort(key=lambda s: int(s.get("last_activity") or 0), reverse=True)
    return [_summary(s) for s in hits]


def read_session(session: str, screen_lines: int = 40, messages: int = 6) -> dict[str, Any]:
    """What a session is doing: the end of its screen (when running) and its last messages.

    session: id (tower_<uuid>), bare uuid, or exact name.
    """
    s = _lookup(session)
    result = _summary(s)
    if s["state"] in ("busy", "active", "starting"):
        n = str(max(1, min(int(screen_lines), 200)))
        result["screen"] = _tower("capture", s["id"], "--lines", n)
    else:
        result["screen"] = ""
    result["messages"] = _last_messages(s.get("transcript", ""), max(0, min(int(messages), 30)))
    return result


def send_to_session(session: str, text: str, force: bool = False) -> dict[str, Any]:
    """Type text into a running session and submit it. Text starting with "/" runs that skill/command.

    session: id (tower_<uuid>), bare uuid, or exact name.
    force: send even while a permission prompt or question is on its screen
           (only when answering that prompt is the point).
    A busy session takes the message after its current turn. A done session that
    Tower stopped is started again first, which can take a minute (started=true
    in the answer). Any other dormant one is refused.
    """
    s = _lookup(session)
    args = ["send", s["id"], "--text-file", "-"]
    if force:
        args.append("--force")
    clean = _typeable(text)
    if not clean.strip():
        raise ToolError("Nothing to send: the text is empty")
    _tower(*args, stdin=clean, timeout=SEND_TIMEOUT)
    started = {"started": True} if s.get("done") and s["state"] == "dormant" else {}
    return {"sent": True, "id": s["id"], "name": _summary(s)["name"], **started}


WAIT_POLL = 3.0
WAIT_MAX = 300
NEEDS_USER = ("needs_reply", "needs_approval")
_sleep = time.sleep
_clock = time.monotonic


def _lookup(session: str) -> dict[str, Any]:
    """_resolve, but something shaped like an id goes straight to the one-session query.

    --id matches exactly, so a name that happens to look like hex just falls
    through to _resolve.
    """
    want = session.strip()
    if re.fullmatch(r"(tower_)?[0-9a-f-]+", want):
        try:
            return _one(want if want.startswith("tower_") else f"tower_{want}")
        except ToolError:
            pass
    return _resolve(want)


def wait_for_session(session: str, timeout_seconds: int = 50) -> dict[str, Any]:
    """Wait until a session needs the user (needs_reply or needs_approval), up to timeout_seconds.

    Use after send_to_session to wait for the reply. When it returns done=false
    the session is still working: call it again to keep waiting.
    When done=true it carries the end of the screen and the last messages.
    A dormant or broken session returns at once (nothing to wait for); one that
    is marked done finished and was stopped, so it returns done=true.
    session: id (tower_<uuid>), bare uuid, or exact name.
    timeout_seconds: how long to wait in this call (5 to 300).
    """
    s = _lookup(session)
    sid = s["id"]
    deadline = _clock() + max(5, min(int(timeout_seconds), WAIT_MAX))
    while True:
        attention = s.get("attention", "")
        if attention == "dormant" and s.get("done"):
            return {**_summary(s), "done": True, "screen": "",
                    "messages": _last_messages(s.get("transcript", ""), 3)}
        if attention in ("dormant", "broken"):
            return {**_summary(s), "done": False, "note": "The session is not running; nothing to wait for."}
        if attention in NEEDS_USER and not _reply_pending(s):
            result = {**_summary(s), "done": True}
            result["screen"] = _tower("capture", sid, "--lines", "30")
            result["messages"] = _last_messages(s.get("transcript", ""), 3)
            return result
        if _clock() + WAIT_POLL > deadline:
            return {**_summary(s), "done": False,
                    "note": "Still working. Call wait_for_session again to keep waiting."}
        _sleep(WAIT_POLL)
        s = _one(sid)


def _reply_pending(s: dict[str, Any]) -> bool:
    """The last message is the user's: a message was just sent and the turn has not started.

    For a moment after send_to_session the screen is idle (needs_reply) before
    Claude picks the message up; that is not the reply.
    """
    if s.get("attention") != "needs_reply":
        return False
    last = _last_messages(s.get("transcript", ""), 1)
    return bool(last) and last[-1]["role"] == "user"


def restore_sessions(sessions: list[str] | None = None, all_dormant: bool = False) -> dict[str, Any]:
    """Start dormant sessions again.

    sessions: ids, bare uuids or exact names. all_dormant: restore every dormant session instead,
    but the done ones: Tower stopped those to free their memory. Name one to start it.
    A session already running counts as restored. Dead or lost sessions cannot be restored.
    """
    if all_dormant:
        dormant = _sessions("dormant")
        targets = [s for s in dormant if not s.get("done")]
    else:
        if not sessions:
            raise ToolError("Give sessions, or all_dormant=true")
        targets = [_resolve(x) for x in sessions]
    skipped = {"done_left_stopped": len(dormant) - len(targets)} if all_dormant and len(dormant) > len(targets) else {}
    if not targets:
        return {"restored": [], "note": "No dormant sessions but done ones" if skipped else "No dormant sessions", **skipped}
    bad = [t for t in targets if t["state"] in ("dead", "lost")]
    if bad:
        names = ", ".join(_summary(t)["name"] or t["id"] for t in bad)
        raise ToolError(f"Cannot restore (directory or transcript is gone): {names}")
    _tower("restore", *[t["id"] for t in targets])
    return {"restored": [{"id": t["id"], "name": _summary(t)["name"]} for t in targets], **skipped}


def _projects() -> list[dict[str, Any]]:
    """`tower project list --json`: the Navigator's projects, then the directories under ~/working."""
    return json.loads(_tower("project", "list", "--json") or "[]")


def _named(want: str, projects: list[dict[str, Any]], sessions: list[dict[str, Any]]) -> list[str]:
    """Existing directories a bare name could mean, besides ~/working/<name>.

    Listed projects first; the directories of sessions only when no listed project has the name, so a
    session in some other folder of the same name does not make a project on the list ambiguous.
    """
    dirs = {p["dir"] for p in projects if p.get("name") == want and Path(p["dir"]).is_dir()}
    if not dirs:
        dirs = {s["dir"] for s in sessions if s.get("dir") and Path(s["dir"]).name == want and Path(s["dir"]).is_dir()}
    return sorted(dirs)


def _project_dir(project: str) -> str:
    """A project directory from a path, a name under ~/working, a project on the Navigator list, or a session's directory name."""
    want = project.strip()
    p = Path(want).expanduser()
    if p.is_absolute():
        if p.is_dir():
            return str(p)
        raise ToolError(f"No such directory: {want}")
    working = Path.home() / "working" / want
    if working.is_dir():
        return str(working)
    dirs = _named(want, _projects(), _sessions())
    if len(dirs) == 1:
        return dirs[0]
    if dirs:
        raise ToolError(f"Several projects are named {want!r}: {', '.join(dirs)}; pass the full path")
    raise ToolError(f"No project {want!r} (looked for ~/working/{want}, the Navigator's projects and the "
                    "directories of existing sessions; list_projects shows the names)")


def list_projects(query: str = "") -> list[dict[str, Any]]:
    """Projects a session can be started in: the Navigator's projects and the directories under ~/working.

    Most recently active first; projects without sessions follow by name. Pass project (not name) to
    start_session or ask_project: it is the name when the name alone finds that directory, else the path.
    query keeps only projects whose name or directory contains every word of it (any case).
    sessions counts Tower's sessions in the project as the Navigator groups them (a worktree's session
    counts for its repository).
    """
    projects = _projects()
    sessions = _sessions()
    activity = {s["id"]: int(s.get("last_activity") or 0) for s in sessions}
    home_working = Path.home() / "working"
    words = query.lower().split()
    out = []
    for p in projects:
        name, directory = p.get("name", ""), p.get("dir", "")
        if not all(w in f"{name} {directory}".lower() for w in words):
            continue
        ids = p.get("sessions") or []
        latest = max((activity.get(i, 0) for i in ids), default=0)
        if (home_working / name).is_dir():
            by_name = str(home_working / name) == directory
        else:
            by_name = _named(name, projects, sessions) == [directory]
        out.append({"name": name, "project": name if by_name else directory, "dir": directory,
                    "registered": bool(p.get("registered")), "sessions": len(ids),
                    "last_activity": _ago(latest) if latest else "", "_t": latest})
    out.sort(key=lambda r: (-r["_t"], r["name"]))
    for r in out:
        del r["_t"]
    return out


def start_session(project: str, prompt: str = "", group: str = "", conductor: bool = False,
                  profile: str = "") -> dict[str, Any]:
    """Start a new Claude session in a project directory, with an optional first prompt.

    project: a directory path, a name under ~/working, or the directory name of an existing session.
    group: name or id of the group the session joins; none when left out. conductor=true makes it
    that group's conductor.
    profile: name of the provider profile to start with. Left out: the group's default, then the
    whole-Tower default, then claude. Pass "claude" to be sure of Claude. The session's content goes
    to that provider: name another than claude only when the user asked for it.
    With a prompt, prompt_delivered says whether Claude took it. False with attention needs_approval
    means a start-up dialog (folder trust) is waiting for the user and the prompt is not sent yet.
    """
    if conductor and not group.strip():
        raise ToolError("conductor=true needs a group")
    directory = _project_dir(project)
    # --no-group: a server started inside a conductor's own session must not join its group unasked.
    where = ["--group", _group(group)["id"]] if group.strip() else ["--no-group"]
    if conductor:
        where.append("--conductor")
    profile_name = _typeable(profile).strip()
    profile_arg = ["--profile", profile_name] if profile_name else []
    if not prompt.strip():
        session_id = _tower("open", directory, *where, *profile_arg).strip()
        return {"started": True, "id": session_id, "dir": directory, **_joined(session_id, group, conductor)}
    # --wait: Claude can stop at a start-up dialog before it takes the prompt
    # (the folder-trust question, #194); the caller must not think it went in.
    out = _tower("open", directory, *where, *profile_arg, "--prompt-file", "-", "--wait", stdin=_typeable(prompt)).split()
    session_id, outcome = out[0], (out[1] if len(out) > 1 else "timeout")
    result = {"started": True, "id": session_id, "dir": directory, "prompt_delivered": outcome == "delivered",
              **_joined(session_id, group, conductor)}
    if outcome == "needs_approval":
        result["attention"] = "needs_approval"
        result["note"] = ("Claude is waiting at its folder-trust dialog (Tower answers it by itself only inside "
                          "CLAUDE_TOWER_TRUST_DIRS, default ~/working); the prompt has not been sent. "
                          "Once the user answers it in the session, Claude takes the prompt.")
    elif outcome != "delivered":
        result["note"] = "Claude had not taken the prompt yet when Tower stopped waiting; check with read_session."
    return result


# --- groups (#239) ---


def _groups() -> list[dict[str, Any]]:
    return json.loads(_tower("group", "list", "--json") or "[]")


def _group(group: str) -> dict[str, Any]:
    """One group by exact id or name."""
    want = group.strip()
    for g in _groups():
        if want and want in (g["id"], g["name"]):
            return g
    raise ToolError(f"No group {want!r}. Use list_groups to see them")


def _group_view(g: dict[str, Any], sessions: list[dict[str, Any]]) -> dict[str, Any]:
    known = {s["id"]: s for s in sessions}

    def brief(session_id: str) -> dict[str, Any]:
        s = known.get(session_id) or {"id": session_id, "state": ""}
        return {"id": session_id, "name": _summary(s)["name"], "attention": _attention(s), "done": bool(s.get("done"))}

    lead = g.get("conductor") or ""
    return {"id": g["id"], "name": g["name"], "conductor": brief(lead) if lead else None,
            "sessions": [brief(i) for i in g.get("sessions", []) if i != lead]}


def _changed(group_id: str) -> dict[str, Any]:
    return _group_view(_group(group_id), _sessions())


def _joined(session_id: str, group: str, conductor: bool) -> dict[str, Any]:
    """Where a session just started for a group ended up: the CLI only warns when it could not place it."""
    if not group.strip():
        return {}
    try:
        s = _one(session_id)
    except ToolError:
        # The session runs: an error here would make the caller start another.
        return {"group_note": "Started, but its group could not be read back; check it with list_groups"}
    out: dict[str, Any] = {"group": s.get("group", ""), "conductor": bool(s.get("conductor"))}
    if not out["group"] or out["conductor"] != conductor:
        out["group_note"] = "Started, but it was not placed in the group as asked; use set_session_group or update_group"
    return out


def list_groups() -> list[dict[str, Any]]:
    """Every group: its name, its conductor (null when it has none) and its other sessions."""
    sessions = _sessions()
    return [_group_view(g, sessions) for g in _groups()]


def create_group(name: str, conductor: str = "") -> dict[str, Any]:
    """Create a group and return it. conductor: a session (id, bare uuid or exact name) to lead it."""
    args = ["group", "new", _typeable(name).strip()]
    if conductor.strip():
        args += ["--conductor", _lookup(conductor)["id"]]
    return _changed(_tower(*args).strip())


def update_group(group: str, name: str = "", conductor: str = "", clear_conductor: bool = False) -> dict[str, Any]:
    """Rename a group, or change who conducts it. Returns the group.

    group: name or id. conductor: a session, which joins the group if it is not in it; the conductor
    before it stays as an ordinary member. clear_conductor=true leaves the group without one.
    """
    if conductor.strip() and clear_conductor:
        raise ToolError("Give either conductor or clear_conductor, not both")
    if not (name.strip() or conductor.strip() or clear_conductor):
        raise ToolError("Nothing to change: give name, conductor or clear_conductor")
    gid = _group(group)["id"]
    lead = _lookup(conductor)["id"] if conductor.strip() else ""
    if name.strip():
        _tower("group", "rename", gid, _typeable(name).strip())
    try:
        if lead:
            _tower("group", "conductor", gid, "--session", lead)
        elif clear_conductor:
            _tower("group", "conductor", gid, "--clear")
    except ToolError as e:
        raise ToolError(f"{e} (the group is already renamed to {name.strip()!r})" if name.strip() else str(e)) from e
    return _changed(gid)


def remove_group(group: str, force: bool = False) -> dict[str, Any]:
    """Remove a group. Its sessions are kept, in no group; one that still has sessions needs force=true."""
    g = _group(group)
    _tower("group", "rm", g["id"], *(["--force"] if force else []))
    return {"removed": True, "id": g["id"], "name": g["name"], "sessions": len(g.get("sessions", []))}


def set_session_group(session: str, group: str = "") -> dict[str, Any]:
    """Move a session into a group, or out of every group when group is empty.

    A session is in one group at most. A conductor that moves stops conducting the group it leaves.
    Returns the group, or for no group the session.
    """
    if not group.strip():
        s = _lookup(session)
        _tower("group", "leave", "--session", s["id"])
        return {"id": s["id"], "name": _summary(s)["name"], "group": ""}
    gid = _group(group)["id"]
    _tower("group", "join", gid, "--session", _lookup(session)["id"])
    return _changed(gid)


ASK_WAIT_DEFAULT = 50


def _ask_view(run: dict[str, Any]) -> dict[str, Any]:
    done = run.get("state") != "running"
    out = {"id": run.get("id"), "state": run.get("state"), "done": done, "dir": run.get("dir"),
           "elapsed_seconds": run.get("elapsed_seconds")}
    if done:
        out["answer"] = run.get("answer") or ""
        if run.get("denied"):
            out["denied"] = run["denied"]
        if run.get("session_id"):
            out["session_id"] = run["session_id"]
    else:
        out["note"] = "Still answering. Call wait_for_ask with this id to keep waiting."
    return out


def _ask_wait(run_id: str, wait_seconds: int) -> dict[str, Any]:
    deadline = _clock() + max(0, min(int(wait_seconds), WAIT_MAX))
    while True:
        run = json.loads(_tower("ask", "show", run_id, "--json"))
        if run.get("state") != "running" or _clock() + WAIT_POLL > deadline:
            return _ask_view(run)
        _sleep(WAIT_POLL)


def ask_project(project: str, question: str, timeout_seconds: int = 300,
                wait_seconds: int = ASK_WAIT_DEFAULT, profile: str = "") -> dict[str, Any]:
    """Ask a throwaway Claude one question (or for one small change) in a project and return its answer.

    It may read and edit files; anything else needing approval is refused, never asked.
    No session is left in Tower, only the question and answer in its ask log; the
    Claude transcript is kept (session_id). Use it instead of send_to_session when
    you want something from another project. Needs no confirmation from the user.
    project: a directory path, a name under ~/working, or the directory name of an existing session.
    profile: the provider profile to run with (its name; the whole-Tower default when left out). The run
    sends what it reads in the project to that provider: name one only when the user asked for it.
    timeout_seconds: the run's time limit (1 to 900); past it the answer so far comes back as state=timeout.
    wait_seconds: how long this call waits (0 to 300). If the answer is not in by then, done=false:
    call wait_for_ask with the id.
    """
    if not question.strip():
        raise ToolError("The question is empty")
    directory = _project_dir(project)
    limit = max(1, min(int(timeout_seconds), 900))
    profile_name = _typeable(profile).strip()
    profile_arg = ["--profile", profile_name] if profile_name else []
    run_id = _tower("ask", "start", directory, "--timeout", str(limit), "--question-file", "-",
                    *profile_arg, stdin=question).strip()
    return _ask_wait(run_id, wait_seconds)


def wait_for_ask(id: str, timeout_seconds: int = ASK_WAIT_DEFAULT) -> dict[str, Any]:
    """Keep waiting for an ask_project question that returned done=false, up to timeout_seconds (0 to 300)."""
    return _ask_wait(id.strip(), timeout_seconds)


# Nothing runs in these, so removing one loses nothing (#182).
REMOVABLE = ("needs_reply", "dormant", "broken")


def _attention(s: dict[str, Any]) -> str:
    return s.get("attention") or {"dormant": "dormant", "dead": "broken", "lost": "broken"}.get(s.get("state", ""), "")


def _why_not_removable(s: dict[str, Any]) -> str:
    """Why removing s without force could lose work, or "" when it cannot."""
    if s.get("state") == "external":
        # Tower has no pane to stop: the process would keep running, unlisted.
        return "running outside Tower"
    attention = _attention(s)
    if attention not in REMOVABLE:
        return attention or "unknown"
    if _reply_pending(s):
        return "a message was just sent to it"
    return ""


def remove_session(sessions: list[str], force: bool = False) -> dict[str, Any]:
    """Take sessions off Tower's list, as deleting them in the Navigator does.

    Each one is stopped and forgotten by Tower; its conversation transcript is kept.
    sessions: ids, bare uuids or exact names.
    A session at work (attention working, background or needs_approval, unknown,
    just sent a message, or running outside Tower) is refused unless force=true,
    which stops it and loses what it was doing. When any session is refused,
    none is removed.
    """
    if not sessions:
        raise ToolError("Give the sessions to remove")
    everything = _sessions()  # one listing for every name: each takes seconds
    targets = list({t["id"]: t for t in (_resolve(x, everything) for x in sessions)}.values())

    def refuse(busy: list[tuple[dict[str, Any], str]], removed: list[dict[str, str]]) -> ToolError:
        names = ", ".join(f"{_summary(t)['name'] or t['id']} ({why})" for t, why in busy)
        done = ", ".join(r["name"] or r["id"] for r in removed) or "none"
        return ToolError(f"Not removed, still at work: {names}. Already removed: {done}. "
                         "Pass force=true to stop and remove anyway")

    if not force:
        busy = [(t, why) for t in targets if (why := _why_not_removable(t))]
        if busy:
            raise refuse(busy, [])
    removed: list[dict[str, str]] = []
    for t in targets:
        if not force:
            # The listing above can be a while old: the session may have started a turn since.
            fresh = _one(t["id"])
            if why := _why_not_removable(fresh):
                raise refuse([(fresh, why)], removed)
        try:
            _tower("delete", t["id"], "--force")
        except ToolError as e:
            done = ", ".join(r["name"] or r["id"] for r in removed) or "none"
            raise ToolError(f"{e} (already removed: {done})") from e
        entry = {"id": t["id"], "name": _summary(t)["name"]}
        if t.get("state") == "external":
            entry["note"] = "Unlisted only: it runs outside Tower and keeps running"
        removed.append(entry)
    return {"removed": removed}


def mark_session_done(session: str, summary: str = "", clear: bool = False) -> dict[str, Any]:
    """Mark a session done with a short summary, or take the mark off (clear=true).

    session: id (tower_<uuid>), bare uuid, or exact name.
    summary: a few lines: the purpose, what was done, and the result (finished,
             or what is left and where it continues).
    A done session stays listed, marked, until the user removes it.
    """
    s = _lookup(session)
    name = _summary(s)["name"]
    if clear:
        _tower("done", "--session", s["id"], "--clear")
        return {"done": False, "id": s["id"], "name": name}
    clean = _typeable(summary).strip()
    if not clean:
        raise ToolError("The summary is empty")
    _tower("done", "--session", s["id"], "--summary-file", "-", stdin=clean)
    return {"done": True, "id": s["id"], "name": name}


ATTENTIONS = ("working", "background", "needs_reply", "needs_approval", "dormant", "broken")
READ_WORKERS = 8


def _status(s: dict[str, Any], max_chars: int) -> dict[str, Any]:
    reply, cut = _last_reply(s.get("transcript", ""), max_chars)
    return {
        "id": s["id"],
        "name": _summary(s)["name"],
        "state": s["state"],
        "attention": _attention(s),
        "last_activity": _ago(int(s.get("last_activity") or 0)),
        "last_reply": reply,
        "truncated": cut,
        **_done(s),
    }


def read_sessions(sessions: list[str] | None = None, attention: list[str] | None = None,
                  max_chars: int = 1500) -> dict[str, Any]:
    """Several sessions at once: name, state, attention and Claude's last reply for each.

    Give either sessions or attention:
    sessions: ids, bare uuids or exact names, returned in that order.
    attention: every session with one of these attention values, most recently
               active first; e.g. ["needs_reply"] for every session waiting for the user.
    max_chars: longest last_reply (100 to 20000). A longer one keeps its end,
               starts with "…" and has truncated=true.
    last_reply is Claude's text since the user's last message (not the summary
    written when the context was compacted). For a session that was just sent a
    message it is still the reply before that message.
    No screen: use read_session for that.
    A session that cannot be found is listed in errors; the others are still returned.
    """
    if bool(sessions) == bool(attention):
        raise ToolError("Give either sessions or attention, not both")
    limit = max(100, min(int(max_chars), 20000))
    if attention:
        unknown = [a for a in attention if a not in ATTENTIONS]
        if unknown:
            raise ToolError(f"Unknown attention {', '.join(unknown)} (expected {', '.join(ATTENTIONS)})")
        rows = [s for s in _sessions() if _attention(s) in attention]  # one listing: it takes seconds
        rows.sort(key=lambda s: int(s.get("last_activity") or 0), reverse=True)
        return {"sessions": [_status(s, limit) for s in rows], "errors": []}

    from concurrent.futures import ThreadPoolExecutor

    wanted = list(dict.fromkeys(x.strip() for x in sessions if x.strip()))
    if not wanted:
        raise ToolError("sessions is empty")

    def by_id(want: str) -> dict[str, Any] | None:
        # One session per id, not the whole list (#184); a name goes to the listing below.
        if not re.fullmatch(r"(tower_)?[0-9a-f-]+", want):
            return None
        try:
            return _one(want if want.startswith("tower_") else f"tower_{want}")
        except ToolError:
            return None

    with ThreadPoolExecutor(max_workers=READ_WORKERS) as pool:
        found = dict(zip(wanted, pool.map(by_id, wanted)))
    errors: list[dict[str, str]] = []
    rest = [w for w in wanted if found[w] is None]
    if rest:
        everything = _sessions()  # once for every name
        for w in rest:
            try:
                found[w] = _resolve(w, everything)
            except ToolError as e:
                errors.append({"session": w, "error": str(e)})
    rows = list({s["id"]: s for s in (found[w] for w in wanted) if s}.values())
    with ThreadPoolExecutor(max_workers=READ_WORKERS) as pool:
        out = list(pool.map(lambda s: _status(s, limit), rows))
    return {"sessions": out, "errors": errors}


TOOLS = [list_sessions, find_sessions, read_session, read_sessions, send_to_session, wait_for_session,
         restore_sessions, list_projects, start_session, remove_session, mark_session_done, ask_project, wait_for_ask,
         list_groups, create_group, update_group, remove_group, set_session_group]


# --- auth ---------------------------------------------------------------------


class AllowGitHubIds(Middleware):
    """Refuse any request whose GitHub user id is not allow-listed.

    GitHubProvider proves who the caller is, not that they are welcome: any
    GitHub account can complete the OAuth flow. The id ("sub") is checked,
    not the login, because a login freed by a rename can be registered by
    someone else.
    """

    def __init__(self, ids: set[str]):
        self.ids = {i.strip() for i in ids if i.strip()}

    def _check(self) -> None:
        from fastmcp.server.dependencies import get_access_token

        token = get_access_token()
        sub = str((token.claims or {}).get("sub", "")) if token else ""
        if not sub or sub not in self.ids:
            raise ToolError("This GitHub account is not allowed to use Tower")

    # Every operation that reveals or does anything. initialize itself is let
    # through so the client gets this message instead of a bare protocol error.
    async def on_list_tools(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_call_tool(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_list_resources(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_read_resource(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_list_resource_templates(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_list_prompts(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)

    async def on_get_prompt(self, context: MiddlewareContext, call_next):
        self._check()
        return await call_next(context)


SIGN_IN_COOKIE = "TOWER_MCP_SIGN_IN"
OTHER_BROWSER = "This sign-in was not approved in this browser. Start again from Claude."


def _claude_only_github_provider(**kwargs):
    """GitHubProvider for claude.ai's redirect URIs only, one browser per sign-in.

    Redirect URIs (#180):

    allowed_client_redirect_uris is not enough in fastmcp 2.14: /register
    stores any redirect_uris, and /authorize falls back to accepting any URI
    the client registered itself. A client registered with an attacker's URI
    could then take the owner's token with one consent click.

    One browser: fastmcp 2.14 looks a sign-in up by its transaction id alone,
    so one that somebody else started and approved could be finished by the
    owner's browser, which hands the owner's access to the other side. Here
    the consent form and the return from GitHub both need a cookie that this
    browser got for this very sign-in.
    """
    from fastmcp.server.auth.providers.github import GitHubProvider
    from mcp.server.auth.provider import RegistrationError
    from starlette.responses import PlainTextResponse

    allowed = {str(u) for u in CLAUDE_REDIRECT_URIS}

    def _only_claude(uris) -> bool:
        return bool(uris) and all(str(u) in allowed for u in uris)

    class ClaudeOnlyGitHubProvider(GitHubProvider):
        async def register_client(self, client_info):
            if not _only_claude(client_info.redirect_uris):
                raise RegistrationError(
                    error="invalid_redirect_uri",
                    error_description="Only claude.ai redirect URIs may register",
                )
            await super().register_client(client_info)

        async def get_client(self, client_id):
            # A client stored before this check is unknown here, so the
            # redirect URIs it registered for itself cannot authorize.
            client = await super().get_client(client_id)
            if client is None or not _only_claude(client.redirect_uris):
                return None
            return client

        def _decode_list_cookie(self, request, base_name):
            # Every sign-in asks: a remembered approval would skip the consent
            # page, for a sign-in started by anyone who knows the client id,
            # and a remembered denial would lock the owner out for a year.
            if base_name in ("MCP_APPROVED_CLIENTS", "MCP_DENIED_CLIENTS"):
                return []
            # Only the exact __Host- name counts, as any site under the same
            # domain can set the others: the plain name, which fastmcp also
            # reads, and lookalikes that starlette's strip() turns into it.
            name = self._cookie_name(base_name)
            sent = [c.split("=", 1)[0] for h in request.headers.getlist("cookie") for c in h.split(";")]
            if [n.strip(" ") for n in sent if n.strip() == name] != [name] or not request.cookies.get(name):
                return []
            return super()._decode_list_cookie(request, base_name)

        async def _submit_consent(self, request):
            form = await request.form()  # cached by starlette; super() reads it again
            if str(form.get("csrf_token", "")) not in self._decode_list_cookie(request, "MCP_CONSENT_STATE"):
                return PlainTextResponse(OTHER_BROWSER, status_code=403)
            response = await super()._submit_consent(request)
            if form.get("action") == "approve" and response.status_code == 302:
                txn_id = str(form.get("txn_id", ""))
                self._set_list_cookie(response, SIGN_IN_COOKIE, self._encode_list_cookie([txn_id]), max_age=15 * 60)
            return response

        async def _handle_idp_callback(self, request):
            # GitHub's own refusal (error=...) carries no access; let it be shown.
            # An empty error= is none to fastmcp, which goes on to sign in.
            if not request.query_params.get("error"):
                state = request.query_params.get("state", "")
                if state not in self._decode_list_cookie(request, SIGN_IN_COOKIE):
                    return PlainTextResponse(OTHER_BROWSER, status_code=403)
            return await super()._handle_idp_callback(request)

    return ClaudeOnlyGitHubProvider(allowed_client_redirect_uris=CLAUDE_REDIRECT_URIS, **kwargs)


def _off_loop(fn):
    """The tool as a coroutine that runs fn in a worker thread.

    The CLI takes seconds; run on the event loop, it would stall every other
    request, OAuth included, for as long.
    """
    import functools

    @functools.wraps(fn)
    async def run(*args, **kwargs):
        return await anyio.to_thread.run_sync(functools.partial(fn, *args, **kwargs))

    return run


def build(no_auth: bool = False) -> FastMCP:
    auth = None
    middleware: list[Middleware] = []
    if not no_auth:
        auth = _claude_only_github_provider(
            client_id=os.environ["GITHUB_CLIENT_ID"],
            client_secret=os.environ["GITHUB_CLIENT_SECRET"],
            base_url=os.environ["TOWER_MCP_BASE_URL"].rstrip("/"),
            required_scopes=["read:user"],
        )
        allowed = os.environ.get("TOWER_MCP_ALLOWED_GITHUB_IDS", OWNER_GITHUB_ID)
        middleware.append(AllowGitHubIds(set(allowed.split(","))))
    server = FastMCP(name="claude-tower", instructions=INSTRUCTIONS, auth=auth, middleware=middleware)
    for fn in TOOLS:
        server.tool(_off_loop(fn))
    return server


def main() -> None:
    no_auth = os.environ.get("TOWER_MCP_NO_AUTH") == "1"
    port = int(os.environ.get("TOWER_MCP_PORT", str(PUBLIC_PORT)))
    if no_auth and port == PUBLIC_PORT:
        # The tunnel forwards this port to the internet.
        raise SystemExit(f"TOWER_MCP_NO_AUTH=1 is refused on port {PUBLIC_PORT}; set TOWER_MCP_PORT to another port")
    build(no_auth=no_auth).run(transport="http", host="127.0.0.1", port=port)


if __name__ == "__main__":
    main()
