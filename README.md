# Claude Tower

> **Under development.** Rough edges and breaking changes are expected.

A tmux plugin for running several Claude Code sessions at once without losing
track of them.

Tower reads `~/.claude/projects/` and tracks the Claude sessions themselves,
not directories or worktrees — a session you started in a plain terminal
counts just as much as one Tower created. Once three or four are running, the
hard part is knowing which one is waiting on you, which is still thinking, and
which produced output you have not read.

```
┌─────────────────────────┬──────────────────────────────────────────┐
│ Sessions [ACTIVE]       │                                          │
│                         │  Claude Code session content             │
│ claude-tower ──── ⚡1    │  displayed here in real time             │
│ ⠹ fix the redraw bug    │                                          │
│ • add queue view        │  Enter / i to type into it               │
│                         │  Escape to come back                     │
│ notes-app ──────────    │                                          │
│ ○ draft the outline     │                                          │
│                         │                                          │
│ j/k:nav ↵:open /:find   │                                          │
└─────────────────────────┴──────────────────────────────────────────┘
       List (30%)                        View (70%)
```

Sessions group under their project. `⚡1` counts live `claude` processes in
that directory Tower does not manage yet; `•` marks output you have not seen.

## Requirements

- tmux 3.2+
- Claude Code CLI (`claude`)
- fzf — recommended; the add flow falls back to a numbered prompt without it,
  and the new-session directory picker (candidates with a tree preview, or type
  a new path) falls back to a readline prompt with Tab completion

## Installation

With [TPM](https://github.com/tmux-plugins/tpm), add to `~/.tmux.conf` and
press `prefix + I`:

```bash
set -g @plugin 'tapoh22334/claude-tower'
```

Or manually:

```bash
git clone https://github.com/tapoh22334/claude-tower ~/.tmux/plugins/claude-tower
# then in ~/.tmux.conf:
run-shell ~/.tmux/plugins/claude-tower/tmux-plugin/claude-tower.tmux
```

Then put the `tower` command on your PATH:

```bash
make -C ~/.tmux/plugins/claude-tower install   # ~/.local/bin/tower; BINDIR=... to change
```

It is a symlink to the installed plugin's `tmux-plugin/scripts/tower.sh`, and
`make update` relinks it, so a pull that moves the CLI cannot leave it dangling.

## Usage

`prefix + t` opens the Navigator. `j`/`k` moves, `Enter` (or `i`) types into the
highlighted session (resuming it first if it is dormant), `Escape` comes back.

| Key | Action |
|-----|--------|
| `j` / `k` | Move down / up |
| `g` / `G` | First / last |
| `/` `n` `N` | Search the list, then jump to the next / previous match (as in vim; an empty `/` clears it) |
| `f` `x` `y` | Jump: a two-letter label appears left of every row — the project's letter, then the row's (`fca` = third project's header, `fcb` = its first session) |
| `Enter` / `i` | Type into the session; a dormant one is resumed first |
| `Escape` | Back to the list (from the right pane) |
| `a` | Add a session — pick a running one, or start a new one (defaults to the cursor's project) |
| `c` | Copy: a new session that continues this conversation (`claude --resume --fork-session`); the original is untouched |
| `p` / `P` | Pick the session's profile / the default for new sessions (below) |
| `D` | Unregister (the directory is left alone) |
| `Tab` / `Shift-Tab` | Filter the list: All / Ask / Reply / Done (below) |
| `v` | Switch the order: by project, or by group (below) |
| `t` | Tile view |
| `:` | Command line: an instruction for Claude, run in the background (below); `:q` quits |
| `?` | Help |

### `:` — quick command (クイック指示)

`:` opens a one-line prompt at the bottom of the list. Type an instruction —
"rename every session to match what it is doing now, using the tower skill" —
and press `Enter`. The prompt closes at once and Claude carries it out in the
background (`claude -p`), starting in the cursor row's directory and told
which row the cursor was on. That row is only used when the instruction
points at it ("this session"); "every session" means every session.

You are not meant to watch it. The right end of the `Sessions` header shows
one mark, and nothing else changes:

| Mark | Meaning |
|---|---|
| `:⠹` | running (`:⠹2` when two run at once) |
| `:✓` | the newest run succeeded; gone after a few seconds |
| `:✗` | a run failed; stays until you open `:` |

A run fails on a non-zero exit, an error, or when Claude reports it did not
carry the instruction out. At the prompt, `↑` / `↓` walk the past
instructions with their result (`✓` done, `✗` failed, `⋯` running) and
start time, and the right-hand pane shows that run's reply, including any
action it was refused; `Esc` gives the pane back to the cursor row.

The run cannot ask for permission, so it may only use the Tower CLI and read
(files, and the shell commands Claude Code treats as read-only); anything else
is refused. The last 100 runs are kept under `~/.claude-tower/quick-cmd/`
(moved from `~/.claude-tower/quick/` on first use). The whole line is a
built-in command only when it is exactly one's name — today only `q` (quit).
There is no `q` key any more, in the list or in the views.

### Session states

| | | |
|---|---|---|
| `⠋⠙⠹…` | Busy | Claude is working (an animated spinner, not one glyph) |
| (blank) | Active | Running, waiting for you, nothing unread |
| `○` | Dormant | Not running — `Enter` resumes it |
| `◇` | External | Live outside Tower; use its own terminal |
| `✗` | Dead | Working directory is gone |
| `?` | Lost | Transcript is gone — press `D` |
| `•` | Unread | New output since you last looked |
| `◐` | Starting | Just launched; no transcript to read yet |
| `⌫` | Deleting | A delete is running against this row |

Busy is read from Claude's pane: the token counter of a running turn, a
background agent still in flight, or a background shell
(`run_in_background`) still running. A busy row says which, right after the
spinner:

| | |
|---|---|
| `✦N` | N background agents running |
| `⚙N` | N background shells running (a dev server, a poll) |

A session whose pane cannot be read falls back to transcript activity in a
45-second window. While Claude shows a permission prompt it hides the shell
count, so a session waiting on you there is not counted busy for its shells.

The last two are transient, and they exist so an action never looks like it
did nothing. `◐` appears the instant you add, copy or resume a session — before
Claude has written anything to read a real state from — and `⌫` marks the row
you are deleting while the delete runs.

### Filter tabs

`Tab` and `Shift-Tab` step through four tabs over the same list; the line
under the header shows each tab's count.

- **All** — every row.
- **Ask** — a permission prompt, a question or the folder-trust dialog is on
  the screen.
- **Reply** — the turn ended and nothing runs: waiting for your next
  instruction.
- **Done** — marked done (✔), or its directory or transcript is gone (✗ / ?):
  read it and close it with `D`.

Tower stops the processes of a done session about a minute after its last
change, to free their memory. The row, the summary and the conversation stay:
`Enter` and `tower send` start it again where it ended. It is not stopped while
something would be lost — a turn or a background task is running, a prompt or a
watch is scheduled, a question is on its screen, its input holds unsent text, a
terminal has it open — and the card says which. A session reopened after it was
done is left alone for 30 minutes. Sessions marked done before Tower did this
keep running until `tower stop --done`.

A filtered tab keeps the project rows of the sessions it shows, and every key
works on it as on All. The row under the cursor stays until the cursor leaves
it, even after it stops matching. `/`, `f`, `n` and `N` go back to All, since
they look through every row. The tabs are worked out by the background
refresh, so a change shows within a few seconds.

### Tile

**Tile** (`t`) — a grid of every session. Refreshes on `r`; `Enter`, `Tab` or
`1`-`9` return to the list.

### Command line

```bash
tower add                      # open the picker
tower add .                    # start a session here, no prompts
tower add /path/to/project -n api   # ...somewhere else, with a name
tower rm <id>                  # unregister; the directory is untouched

tower rename "payments 移行"   # rename the session you are in (Navigator row)
tower rename --clear --session <id>   # back to the first-prompt title
tower open ~/working/foo --prompt-file -   # new session there; stdin = first prompt
tower project new bar          # ~/working/bar + git init + first session

tower list --long              # id, state, name, title, dir, transcript (tab-separated)
tower list --state dormant     # just the ids in that state, one per line
tower restore <id> <id> ...    # restore several; one failing does not stop the rest
tower stop --done --dry-run    # which done sessions can be stopped, and why the others not
tower stop --done              # stop them now: result, id, name, reason (tab-separated)

tower group new "Payments" --conductor <id>   # put sessions in a group (below)
tower open ~/working/foo --group Payments      # new session in that group

tower ask start ~/working/foo "where is the config read?"   # prints a run id at once
tower ask show <id> --wait 120 # state (running/ok/timeout/failed), the answer, the session id
tower ask list                 # past questions, newest first
```

`ask` puts one question to a throwaway Claude in a directory. Tower keeps no
session of it and no Navigator row, only the question and the answer
(`~/.claude-tower/ask/`, newest 100). Claude keeps its transcript as for any
session, and `show` prints its session id. That Claude runs with the
directory's settings, CLAUDE.md and hooks, and may read and edit files; any
other call that needs approval is refused, never asked. It is stopped at its
time limit (`--timeout`, default 300 s, at most 900), handing back what it had
written so far. It is how a Claude session asks about another project, or has
a small change made there, without typing into the session working there; the
MCP server offers it as `ask_project` / `wait_for_ask`.

`rename`, `open` and `project new` are meant to be run from *inside* a session — by you, or by
Claude through the bundled `skills/tower` skill ("この名前にして", "foo で続けて",
"新しいプロジェクト bar を始めて"). The skill also carries the naming rule and the
steps for whole-list requests ("全セッションの名前を付け直して",
"休眠中のを全部戻して"), built on `list --long` and `restore <id>...`, one command
per call. They never prompt; the new or renamed
session id is the only thing on stdout. `open` and `project new` start the new
session in the background: the Navigator's selection and view pane stay where
they were, the new row shows the new-session mark, and the session you are in
is left alone.
To make the skill available: `ln -s "$PWD/skills/tower" ~/.claude/skills/tower`.

### Projects

A project is listed as long as it is in the registry
(`~/.claude-tower/metadata/projects.list`), which every session start fills
in for you; deleting a project's last session leaves its header in place.
The header is a row: `j`/`k` stop on it, the right pane shows the project
(directory, branch, session count), `Enter` starts a session there,
and `D` drops an empty project from the list (`tower project rm <dir>` does
the same from a shell). The directory itself is never touched.

### Groups

A group is a set of sessions working towards one result. It is separate from
projects: one group may span several, and one project may hold sessions of
several groups. A session is in one group at most, or in none. A group may have
one **conductor**, the session that hands out the work of the group.

```bash
tower group new "Payments" --conductor <id>   # prints the group's id
tower group join "Payments" --session <id>    # leave --session <id> takes it out
tower group conductor "Payments" --session <id>   # an id or a name; or --clear
tower group list                              # name, id, conductor, sessions (--json)
tower group rename "Payments" "Billing"
tower group rm "Billing" --force              # the sessions stay, in no group
tower list --group "Payments"                 # the ids in it
```

A new session joins a group when you name one (`--group` on `open`, `add` and
`project new`), when you start it from a row of that group in the Navigator, or
when the group's conductor starts it (`--no-group` keeps it out).

`v` in the Navigator orders the list by group: each group, its projects, their
sessions, and last the sessions in no group. The conductor is on the group's
heading behind `⚑`, so `Enter` there opens it. `by group` at the end of the tab
line says which order you are looking at; Tower remembers it.

```
Checkout v1.1  ⚑ ⠋ release lead
  checkout
    ⠋ fix the portrait controls
    ✔ store texts
  website
      swap the product page

No group
  dotfiles
    ○ hook cleanup
```

When a session of the group is marked done (`tower done`), Tower types one line
into its conductor: the session, the group, the report's URL when the summary
holds one, and the command that prints the summary. While the conductor cannot
take it — it is dormant, marked done, has a prompt on its screen or a half-typed
line — the notice is kept, the heading shows `[1 notice]`, and it is delivered
later. Tower only keeps who is in which group and who conducts it. What a
conductor does with that is up to the session.

`tower` lives at `tmux-plugin/scripts/tower.sh` (`make install` links it onto PATH). Removing a session only drops
Tower's registry entry — the transcript survives, so `a` can re-add it.

### Profiles

A profile is a name for a set of environment variables Claude Code reads — the
endpoint, model and credentials of a provider — so a session can run against a
provider other than Claude without spending your Claude quota. The name is
lowercase letters, digits, `-` or `_`, up to 16 characters; `claude` is
reserved and sets nothing.

Write each profile as `KEY=VALUE` lines in
`~/.claude-tower/profiles/<name>.env`. Secret values (keys, tokens, passwords)
must come from a file, never from the definition:

```bash
# ~/.claude-tower/profiles/example.env
ANTHROPIC_BASE_URL=https://api.example.com/anthropic
ANTHROPIC_MODEL=example-model
ANTHROPIC_AUTH_TOKEN=@file:~/.config/example/token
```

A profile that sets `ANTHROPIC_BASE_URL` must set its own credential, and Tower
drops Claude's own `ANTHROPIC_*` credentials before starting such a session.
The credential must be `ANTHROPIC_AUTH_TOKEN`: Claude Code asks before it uses an
`ANTHROPIC_API_KEY`, and after a "No" it would send your Claude login to that
endpoint. For the same reason Tower refuses to start such a profile where a
Claude settings file sets an endpoint or credential of its own.
Key values never appear on screen, in the logs or in the session record;
`tower profile list` shows only the name, the default mark, the endpoint, the
model and why a definition is unusable.

```bash
tower profile list                 # every profile and its default mark
tower profile default example      # new sessions start with example
tower profile switch example --session <id>   # move a live session, keeping its talk
tower group profile "Payments" example        # the group's default for new sessions

tower open ~/working/foo --profile example    # start one session with it
tower ask start ~/working/foo --profile example "where is ..."
```

The Navigator marks a non-claude session with `[name]` ahead of its title and
shows `new: name` in the header while a default is set. `p` moves the session
under the cursor to another profile (a dormant one only records it), `P` sets
the default for new sessions, and `Ctrl-P` in the first-instruction prompt
cycles the profile of the session being started.

Moving a session hands its whole conversation, including the files Claude read
in it, to the new endpoint. Claude Code asks about that when a conversation
changes accounts; since you asked for the move, Tower answers it for you, and
the talk goes on as a copy while the original transcript stays as it was. The
same question outside a move is left on screen for you.

A conversation in Claude's experimental Code Mode cannot be resumed through
another endpoint, so Tower refuses to move it and leaves it running. To have
Claude sessions you can move later, start them with a profile that turns Code
Mode off, for instance as the default for new sessions:

```bash
# ~/.claude-tower/profiles/claude-plain.env  (your Claude login, no Code Mode)
CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0
```

While a session runs on another endpoint, the claude.ai connectors are off:
Claude Code needs your claude.ai login for them.

### From the Claude app

`mcp-server/` is an MCP server that offers Tower to a remote client, such as the
Claude app on a phone. Once it runs and is registered as a connector in Claude,
you ask in your own words, and Claude calls Tower's tools. An example:

```
You:    Is any session waiting for me?
Claude: Two are. "release lead" ended its turn and asks which date to use.
        "hook cleanup" shows a permission prompt for a file edit.
You:    Tell the release lead to use Friday.
Claude: Sent to "release lead". It is working again.
```

The settings and the sign-in are described at the top of
`mcp-server/tower_mcp.py`, and the systemd unit is `mcp-server/tower-mcp.service`.

## Configuration

```bash
# ~/.tmux.conf
set -g @tower-prefix 'T'          # default: t
```

```bash
export CLAUDE_TOWER_PROGRAM="claude"   # what a new session runs
export TOWER_FINDER="fzf --height=80% --reverse --no-multi"
export TOWER_BUSY_WINDOW=45            # seconds before busy → idle
export TOWER_LIST_MAX_WIDTH=80         # list content width bounds
export TOWER_LIST_MIN_WIDTH=50
```

<details>
<summary>Less common</summary>

```bash
export CLAUDE_TOWER_METADATA_DIR="$HOME/.claude-tower/metadata"
export CLAUDE_PROJECTS_DIR="$HOME/.claude/projects"
export CLAUDE_TOWER_NAV_SOCKET="claude-tower"
export CLAUDE_TOWER_SESSION_SOCKET="claude-tower-sessions"
export TOWER_TAIL_REFRESH=2            # tail/queue redraw interval
export TOWER_QUEUE_REFRESH=2
export TOWER_REBUILD_MIN_GAP=10        # quiet period between list rebuilds
export CLAUDE_TOWER_LIST_JSON_TTL=10   # seconds `tower list --json` reuses its answer (0: never)
export CLAUDE_TOWER_NAV_IDLE_GAP=60     # quiet period between list rebuilds while no terminal is attached
export CLAUDE_TOWER_HOOKS=1             # 0: start Claude without Tower's hooks; 1: CLAUDE_TOWER_PROGRAM is a wrapper that passes --settings on
export CLAUDE_TOWER_EVENTS_KEEP_MONTHS=24   # months of the session record to keep
export CLAUDE_TOWER_STOP_DONE=1         # 0: do not stop a session because it is done
export CLAUDE_TOWER_DEBUG=1            # verbose logging
```

</details>

## How it works

Tower runs its UI and your sessions on separate tmux servers, so it never
disturbs the tmux you were already using:

| Server | Socket | Role |
|--------|--------|------|
| Navigator | `claude-tower` | The UI |
| Session | `claude-tower-sessions` | Where Claude sessions run |
| Default | yours | Untouched |

It keeps almost no state. What a session *is* comes from Claude's own
transcript — whether it exists, when it was last active, its working
directory. Tower's registry only maps a `tower_<uuid>` to the Claude session
it came from, plus a name if you gave one. That is why unregistering never
destroys anything, and why a session started outside Tower can be adopted.

### The session record

Tower keeps a record of what happened to each session, for programs that
measure how sessions are used. It holds times, states and ids, never a prompt,
a reply, a summary or a session's name.

Tower starts Claude with `--settings` and a file of hooks
(`~/.claude-tower/metadata/session-hooks.json`), so Claude itself says when a
turn starts, ends or waits for you. Your own hooks keep running, and a
`claude` you start yourself is not touched. Tower leaves its hooks out when the
program is not called `claude` (unless `CLAUDE_TOWER_HOOKS=1`), when
`CLAUDE_TOWER_PROGRAM` already has `--settings`, and with
`CLAUDE_TOWER_HOOKS=0`. The state of such a session is read from its screen, as
is that of a session started before Tower had hooks, until it is restarted.
`tower list --json` says which it is (`"hooks"`), and for a done session that
still runs why it was not stopped (`"held"`).

The record is `~/.claude-tower/metadata/events/events-YYYY-MM.jsonl`, one JSON
object per line, 512 bytes at most. Ignore keys and events you do not know; a
`v` other than 1 means a key changed its meaning.

| Key | In | Meaning |
|-----|----|---------|
| `v` `ts` `id` `ev` `src` | every line | version (1), time (Unix seconds), Tower session, event, who wrote it (`hook` or `tower`) |
| `state` | `run`, `state`, `input` when it changed | `working`, `background`, `needs_reply` or `needs_approval` |
| `from` `peer` | `input` | who sent the prompt: `owner`, `session` (`peer` is its id) or `auto` (Claude Code itself) |
| `why` `cid` | `run` | `start`, `resume` or `clear`; Claude's own session id |
| `project` | `created`, `done`, `undone`, `stopped`, `removed` | project directory |
| `created` | `done`, `removed` | when the session was registered |
| `renew` | `done` | `true` when it was done already and only the summary changed |
| `done` | `removed` | whether it was marked done |

Lines are nearly in the order of their times, not exactly: sort by `ts` if you
need the last one.

Events: `created`, `run` (Claude started), `input` (a prompt), `state`, `end`
(Claude ended), `done`, `undone`, `stopped` (Tower ended a done session's
processes), `removed`.

A prompt sent with `tower send` or `tower open --prompt` counts as `session`
when the command runs inside a Claude session, and as `owner` otherwise. A
program that knows better sets `CLAUDE_TOWER_SENDER` to `owner`, `session` or
`auto`.

## Troubleshooting

```bash
make status    # servers, sessions, state files
make update    # pull the installed plugin, relink tower, restart Navigator and MCP server
make reset     # last resort — kills every running Claude session
```

A change that seems not to take effect is usually the plugin running from a
different copy than the one you edited; `tmux list-keys | grep tower` shows
which path is bound. Reloading tmux config alone does not restart a running
Navigator — use `make update`.

The log is at `~/.claude-tower/metadata/tower.log`, written always and never
rotated. `CLAUDE_TOWER_DEBUG=1` makes it verbose.

`make reset` kills both Tower servers, so **every running Claude session dies
with it**. Registrations survive as `○` dormant and `Enter` resumes them.

## License

MIT
