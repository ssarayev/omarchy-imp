# Keeping it fresh

The imp runs on a small local model. It's quick and private, but it only knows what you tell it:
`persona.md`, `about.md`, the short files in `context/`, the lines you liked and disliked, and
what's on screen. After a few weeks the same context gives the same lines. **The imp is only as
good as its context.**

The fix is to let something smarter keep that context current. Your frontier model or coding agent
(Claude Code, Codex, OpenCode, ...) already knows what you're working on. Every so often, have it:

- update `about.md` and `context/*.md` (projects, interests, callbacks, lore),
- **replace `context/fresh.md`** with 4-8 true, surprising facts tied to your interests. These are
  tangent seeds: the local model is bad at recalling facts on its own, but good at riffing on the
  ones it's given. Until that file has your own lines, tangents use a bundled set of neutral
  facts; your `fresh.md` replaces that set completely (nothing is mixed in),
- tune the cadence and the line mix in `config.toml` based on what you've been liking.

There are two ways to do it:

| | Frontier refresh (this page) | Self-refresh (built in) |
|---|---|---|
| Who writes | your coding agent / frontier model | the imp's own local model |
| What | about.md, context/*.md, fresh.md, cadence | only `context/self-fresh.md` |
| Fact quality | good, can verify | local models can invent facts |
| Setup | paste a prompt, or a cron/timer | `self_refresh = true` in config.toml |
| Default | your choice, nothing runs by itself | off |

You can use both: they write different files and never fight.

## The prompt

Print it any time with `imp refresh-prompt`. `install.sh` also copies it to
`~/.config/omarchy-imp/refresh-prompt.md`. Paste it into your agent while it's running in
`~/.config/omarchy-imp`, or run it headless (below).

```text
You are refreshing the context files of omarchy-imp, a small, kind familiar that lives in my
desktop bar and writes one short line about a minute using a small local LLM. The imp is only as
good as its context, and you know far more than it does. The current directory is its config
directory (usually ~/.config/omarchy-imp).

Read first: about.md, every context/*.md, config.toml, and (read-only) liked.md and disliked.md,
which show my taste in lines. Use what you already know about me and my current work, if anything.

You MAY edit only:
- about.md: who I am, what I'm doing these days, what interests me and what would help me. At most 15 lines.
- context/*.md (not *.example.md): projects.md, interests.md, callbacks.md, lore.md, and others if useful.
  Keep at most about 6 context files.
- context/fresh.md: REPLACE it completely every time with 4-8 tangent seeds: surprising, TRUE facts
  tied to my current interests and projects, one per line.
- config.toml, only these keys: [modes] weights, gap_seconds, quiet_start, quiet_end, candidates.
  Change them only with a reason (e.g. liked.md is full of tangents: raise tangent; I work late:
  move quiet hours). Keep gap_seconds >= 30 and candidates between 1 and 4.

Never touch: persona.md, liked.md, disliked.md, refresh-prompt.md, any *.example.md, any code,
anything outside this directory. Do not run commands that change the system.

Rules for everything you write:
- One fact per line, short lines (under about 140 characters), "- " bullets.
- Facts must be TRUE and verifiable. No opinions, no invented facts, no guesses. If you are not
  sure something is true, leave it out instead of marking it uncertain.
- No sensitive data: no money, addresses, health, family names or ages, credentials, tokens,
  or anything confidential from an employer.
- Keep files small: the imp reads only the first ~12 lines / 1500 characters of each context file
  and ~15 lines of about.md. Lines starting with # are ignored by the imp.
- Prefer specific, current, useful or interesting details over generic ones. Drop stale items.
- The imp serves me: never write jokes, teasing or mockery about me, my projects or my habits,
  and nothing a line could use to poke fun at me. Callbacks are warm, never mocking.

When done, reply with a brief summary of what changed per file (a few lines, no full contents).
```

## One-shot

From the config dir:

```bash
cd ~/.config/omarchy-imp
claude -p "$(cat ~/.config/omarchy-imp/refresh-prompt.md)" --permission-mode acceptEdits
```

`acceptEdits` lets Claude Code edit files in the current directory without asking. To be stricter,
add `--allowedTools "Read,Edit,Write"` so it can't run shell commands. Other agents have
equivalents, e.g. `codex exec "$(cat refresh-prompt.md)"` or `opencode run "$(cat refresh-prompt.md)"`;
check your tool's docs for its non-interactive and permission flags.

Review the result the first few times (`git init` in the config dir makes this easy:
`git diff` after each run). The imp picks up changes on its next line, no restart needed.

## Scheduled (daily)

Whether to run an agent unattended on your machine is your call. It uses your agent's
subscription or API credits, and it edits files without asking. Start with the one-shot above;
schedule it once you trust the output.

**cron** (`crontab -e`). cron has a minimal `PATH`, so use the full path to your agent
(`command -v claude`):

```cron
# 09:30 every day: refresh the imp's context
30 9 * * * cd "$HOME/.config/omarchy-imp" && "$HOME/.local/bin/claude" -p "$(cat refresh-prompt.md)" --permission-mode acceptEdits --allowedTools "Read,Edit,Write" >> "$HOME/.cache/omarchy-imp/refresh.log" 2>&1
```

**systemd user timer**: two files in `~/.config/systemd/user/`.

`imp-refresh.service`:

```ini
[Unit]
Description=Refresh omarchy-imp context with a frontier model

[Service]
Type=oneshot
WorkingDirectory=%h/.config/omarchy-imp
# Adjust the path to your agent (command -v claude).
ExecStart=/bin/sh -c 'exec "$HOME/.local/bin/claude" -p "$(cat refresh-prompt.md)" --permission-mode acceptEdits --allowedTools "Read,Edit,Write"'
```

`imp-refresh.timer`:

```ini
[Unit]
Description=Daily omarchy-imp context refresh

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
```

Then `systemctl --user daemon-reload && systemctl --user enable --now imp-refresh.timer`.
Output goes to `journalctl --user -u imp-refresh`. Note that a headless run only knows what's in
the files (and whatever memory your agent keeps); running it by hand from a session where the
agent has seen your recent work gives richer results.

## Cadence via config

The refresh prompt may tune these in `config.toml`; you can of course edit them yourself:

```toml
gap_seconds = 60      # seconds between attempts while you're present
quiet_start = 2       # no automatic lines from 02:00...
quiet_end = 8         # ...until 08:00
candidates = 2        # candidates per attempt; the model picks the best or stays silent

[modes]               # relative weights of the kinds of line
tangent = 35          # raise this if you keep liking tangents (and keep fresh.md fresh)
lore = 20
nudge = 20            # breaks, hydration, limits, welcome back
status = 15           # factual system notes ("GPU at 85%, 72C")
callback = 10         # a warm look back at something you liked
```

## Self-refresh

Off by default. In `config.toml`:

```toml
[refresh]
self_refresh = true
self_refresh_hours = 24
```

When it's on, and at most once per `self_refresh_hours` (the last run's timestamp is kept in
`~/.cache/omarchy-imp/self-refresh-at`), while you're present, not muted, and outside quiet hours,
the imp asks its own local model for 4-6 tangent seeds based on `about.md`,
`context/interests.md`, `context/projects.md` and today's day log. It writes them to
`context/self-fresh.md` (never `fresh.md`). The result is cleaned up: numbering and quotes are
stripped, lines over 160 characters or containing URLs are dropped, at most 6 are kept, and if
fewer than 2 survive the previous file stays as it is.

**Limitation, honestly:** the prompt asks for well-known facts it's highly confident about, but
small local models still produce plausible-sounding nonsense now and then. Treat self-refresh as
"some variety for free" and the frontier refresh as the one for facts. Delete
`context/self-fresh.md` any time; it'll be rewritten on the next run.
