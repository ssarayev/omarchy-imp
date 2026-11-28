# omarchy-imp

**A kind, useful local-LLM familiar for your Omarchy / Hyprland bar.**

<!-- TODO: screenshot -->
*Screenshot coming soon: a small pill in the bar reading "GPU at 85%, 72C. Plenty of headroom left."*

The imp lives in your top bar and, about once a minute while you're at the computer, says one short,
helpful or pleasant line: a nudge to take a break or drink water, a factual system note, an
interesting fact tied to your interests, a quote, or some encouragement. It is at your service and
never jokes about you, your projects or what you do. It runs entirely on a local [Ollama](https://ollama.com) model. The default persona is Imp, a
messenger of the gods who now lives in a narrow apartment between the clock and the tray, glad to help.

## Features

- **One line at a time**, in the bar, readable over any wallpaper, next to a small pixel-art imp
  drawn in your theme's colors. Hover for the last few lines, click for a menu.
- **Knows what's going on**: focused app and git project, browser tab titles, music, today's
  commits, Obsidian notes edited today (optional), system load, theme changes, coding-agent usage
  limits, time away. Each signal can be turned off.
- **Five kinds of line** with weights you set: tangent (true facts), lore, nudge, status (system numbers), callback. No jokes or teasing about you, by design.
- **Picky**: writes several candidates, filters out dull or repetitive ones, lets the model pick
  the best, or stays silent if nothing is worth saying.
- **Learns your taste**: middle-click to like (becomes an example), shift-click for "never again".
- **Kind to your GPU**: no calls while you're away or in quiet hours, and the model is unloaded.
- **Keeps itself fresh**: a ready-made prompt for your coding agent to refresh its context, plus
  an optional self-refresh. See [Keeping it fresh](#keeping-it-fresh).

## Requirements

- [Omarchy](https://omarchy.org) with its stock Quickshell bar (developed on Omarchy 4.0 alpha)
- Python 3.11+ (stdlib only)
- Ollama and any local model
- Optional: `nvidia-smi` for GPU stats; `pactl` (PipeWire/Pulse) and MPRIS (`busctl`) so playing
  media counts as presence; `hyprctl` for window info (without it, the imp still works with less to go on)

## Install

```bash
git clone https://github.com/ssarayev/omarchy-imp.git
cd omarchy-imp
./install.sh --add-widget      # or ./install.sh and add the widget yourself
ollama pull gemma3:12b         # the installer offers this if the model is missing
imp init                       # creates about.md + context/*.md from the examples
imp doctor
```

`install.sh` is user-level only (no sudo) and safe to re-run for upgrades. It copies the plugin to
`~/.config/omarchy/plugins/imp`, the `imp` command to `~/.local/bin`, a starter config to
`~/.config/omarchy-imp` (never overwriting yours), and enables `imp.service` (systemd user unit).
Flags: `--add-widget`, `--no-service`, `--model NAME`, `--pull`, `--yes`, `--dry-run`.
Paths can be overridden with `IMP_CONFIG_DIR`, `IMP_PLUGIN_DIR`, `IMP_UNIT_DIR`, `IMP_BIN_DIR`.

Without `--add-widget`, add the widget in the bar settings, or put `{"id": "imp"}` into
`bar.layout.right` in `~/.config/omarchy/shell.json`. If it doesn't appear, reload the shell
with `omarchy restart shell`.

Uninstall with `./uninstall.sh` (keeps your config and cache; `--purge-config` deletes them).

## Configure

Everything lives in `~/.config/omarchy-imp/` and is picked up live, no restart needed.
Lines starting with `#` are ignored; files named `*.example.md` are templates and are ignored too.

| File | What it is |
|---|---|
| `config.toml` | model, cadence (`gap_seconds`), quiet hours, candidates, line weights, signals, refresh |
| `persona.md` | who the imp is and how it talks (default: Imp) |
| `about.md` | who you are, so the imp can be useful (first ~15 lines used) |
| `context/*.md` | short notes: `projects`, `interests`, `callbacks`, `lore`, ... one or two per line (first ~12 lines each) |
| `context/fresh.md` | true tangent seeds, meant to be replaced regularly by your coding agent |
| `liked.md` | lines you liked; used as examples of your taste |
| `disliked.md` | lines you hated; similar lines are filtered out |

Environment: `IMP_MODEL` (model if `config.toml` doesn't set one), `IMP_OLLAMA` (default
`http://127.0.0.1:11434`), `IMP_CONFIG_DIR`, `IMP_CACHE_DIR` (also respected by the widget).

Widget settings (in the bar's widget settings / `shell.json`): `maxWidth` (640), `screen`
("" = all screens, otherwise a substring of the monitor name, model or manufacturer), `pillOpacity`
(0.78), `idleSeconds` (300), `iconScale` (1; 2 doubles the icon for tall bars), `iconColor`
(`"accent"`, or `"foreground"` to draw the imp in the header's text color).

## Bar controls

| Action | Effect |
|---|---|
| Click | open / close the menu |
| Middle-click | like: a brief glow, the line goes to `liked.md` and becomes an example |
| Shift-click | never again: goes to `disliked.md`, the line is replaced |
| Right-click | mute / unmute (until you unmute) |
| Hover | the last few lines |

The menu shows the full current line and how long ago it was said, plus:

| Button | Effect |
|---|---|
| New line | ask for a new line now |
| Copy | copy the line to the clipboard (`wl-copy`) |
| Like / Dislike | same as middle-click / shift-click |
| Mute 1h / Unmute | silence the imp for an hour, or lift any mute |
| Tell me more | a 2-4 sentence explanation of the line from the local model, shown in the menu |

The same from a terminal: `imp poke`, `imp like`, `imp dislike`, `imp more`, `imp mute`,
`imp mute 1h` (also `30m`, `1h30m`, or plain minutes: `imp mute 45`), `imp unmute`,
plus `imp status`, `imp logs`, `imp restart`, `imp doctor`, `imp help`.

### What the icon shows

| State | Look |
|---|---|
| Present | full color |
| Away (no input, nothing playing) | dimmed; the line stays visible |
| Thinking (a model call is running) | a slow, soft pulse |
| Muted or quiet hours | faint, and the line is hidden |
| Error (e.g. Ollama unreachable) | drawn in the bar's urgent color |

If several apply, the first in this order wins: error, muted/quiet, thinking, away, present.

## How it works

- **Two parts.** `imp.py` is a small systemd user service that watches the desktop and talks to
  Ollama. The QML widget only reads `~/.cache/omarchy-imp/state.json` and touches files there
  (`poke`, `more`, `muted`, `like`, `dislike`, `idle`). The model never runs inside the shell.
- **State.** Besides the line and history, `state.json` carries the flags the widget draws:
  `present`, `quiet`, `muted`, `muted_until`, `status` (`ok`, `thinking` during a model call, or
  `error: ...`), `version`, and the last `more` answer. The service rewrites it whenever one of
  these changes, not only when there's a new line.
- **The icon.** A 16x14 pixel-art imp, embedded in the widget and drawn at whole pixels. Its five
  tones come from the same colors the header uses, so it follows theme changes live: the base is
  the theme accent; the light tone mixes in the bar text color; the dark and shade tones mix in
  the bar background; the eyes and mouth are the bar background itself. The source pixels live in
  `assets/imp-sprite.json` (also a 25x20 version for logos); `tests/smoke.sh` checks the widget's
  copy matches.
- **Mute.** The `muted` file being present means muted. Empty means until you unmute; a unix
  timestamp means until then, after which the service removes the file by itself.
- **Tell me more.** The widget touches `more`; the service asks the model for a short, factual
  explanation of the current line (same persona, `think: false`, "I'm not sure" rather than
  guessing) and stores it in `state.json`. It's user-initiated, so like a click for a new line it
  also works while away or muted, at most once every 20 seconds.
- **Presence.** You're present if you used the keyboard or mouse in the last 5 minutes, *or*
  audio/video is actually playing (watching a film hands-off counts). While away, muted, or in
  quiet hours (default 02:00-08:00) there are **no automatic Ollama calls** and the model is
  unloaded once (`keep_alive 0`) to free the VRAM. A new line or "tell me more" from the menu
  still makes one call; the model is unloaded again right after.
- **Cadence.** One attempt every `gap_seconds` (60) while present. Coming back from a break of 10+
  minutes gets a welcome-back line sooner.
- **Line modes.** Each attempt picks a kind by weight: tangent 35, lore 20, nudge 20, status 15,
  callback 10. (Old configs that still list `roast` are fine: unknown kinds are ignored.)
- **Candidates, filter, pick.** The model writes `candidates` lines; too long, questions, stat
  recitals and anything similar to recent or disliked lines are dropped; with 2+ survivors the
  model picks the best or answers 0 for silence.
- **Rating loop.** Liked lines become examples, disliked lines become filters.
- **Rotating context.** One or two context files go into each prompt (lore for lore lines, callbacks
  for callbacks, fresh/self-fresh for tangents), so prompts stay short and lines vary.
- A day log (`day-*.json`: apps, projects, songs, breaks) gives it callbacks across the day.

`python3 ~/.config/omarchy/plugins/imp/imp.py --dry-run` prints what the imp sees and the exact
prompts it would send, without calling Ollama. `--once` generates a single line and exits.

## Models

Any Ollama model works. Good starting points (pick what fits your VRAM):

- `gemma3:12b` (default), `gemma4:12b`
- `qwen3:8b`, `qwen3:14b`

Notes: small models (≤4B) tend to get too poetic or vague; 8-14B is the sweet spot. The imp asks
for non-thinking mode (`think: false`), so reasoning models answer directly instead of returning
empty text. Change the model in `config.toml`; `imp doctor` tells you if it isn't pulled yet.

## Keeping it fresh

Out of the box the imp has solid defaults: a persona, generic lore, and whatever's on your screen.
But it's only as good as its context, and a small local model can't keep up with your life (or
recall facts reliably) on its own. Two ways to fix that:

1. **Frontier refresh (recommended).** Let your coding agent or frontier model (Claude Code,
   Codex, OpenCode, ...) update `about.md`, `context/*.md`, `context/fresh.md` (true tangent
   seeds) and the cadence in `config.toml`. `imp refresh-prompt` prints a ready-to-paste prompt
   with strict rules (only those files, true facts only, no sensitive data, small files).
   Run it by hand or daily with cron or a systemd timer: see [REFRESH.md](REFRESH.md).
2. **Self-refresh (optional, off by default).** With `[refresh] self_refresh = true`, the imp asks
   its own local model once a day for a few tangent seeds from your about/interests/projects and
   writes them to `context/self-fresh.md`. Free and private, but local models can invent facts.

Trade-off: the frontier refresh is better at facts and knows your recent work, but costs credits
and runs an agent with file access. Self-refresh is free and local but shallower. They write
different files, so you can use both.

## Privacy

- Everything runs locally. The only network calls go to your local Ollama (`IMP_OLLAMA`).
- What it reads: the focused window's title, browser tab titles, today's git commit messages in
  repos it sees (opened in a terminal or listed in `extra_repos`), Obsidian note titles edited
  today (if enabled), and CPU/RAM/GPU usage. Each can be turned off in `[signals]`.
- State and day logs live in `~/.cache/omarchy-imp/`; day logs are kept for 7 days.
- Don't commit your personal files (`about.md`, `context/*.md`, `liked.md`, `disliked.md`,
  `config.toml`) if you fork this repo; `.gitignore` covers them.

## Troubleshooting

- **Start with `imp doctor`**: it checks Ollama, the model, optional tools, the widget and the service.
- **Logs**: `imp logs` (`journalctl --user -u imp -f`). Every Ollama call and every line is logged.
- **Widget not showing**: check it's in the bar layout (`imp doctor`), the `screen` widget setting
  is empty or matches your monitor, then `omarchy restart shell`.
- **The imp turns the urgent color / "error: ollama unreachable"**: Ollama isn't running (`systemctl enable --now ollama`).
  The imp retries with backoff and recovers by itself.
- **Empty or no lines with a thinking model**: make sure your Ollama is recent enough to honour
  `think: false`, or use a non-reasoning model.
- **It's quiet**: it stays silent when no candidate is good enough, when you're away, muted, or in
  quiet hours. Click it and choose "New line" to force one.

## Roadmap

- **Smarter lines.** Context-aware triggers (active window title, git branch,
  failed builds, high temperatures). Write more candidates and let a judge keep
  only the strong ones, skip a turn rather than show a weak line, and keep a
  short memory of recent topics so it doesn't repeat itself.
- **Polish and trust.** Documented config defaults, stronger `imp doctor` health
  checks, clearer logs, versioned releases, an AUR package, and an explicit
  privacy note that everything stays local.
- **Presentation.** A screenshot and a demo GIF, a logo, a changelog, and CI
  that runs the tests and `tests/smoke.sh`.

## Contributing / License

Issues and pull requests are welcome; keep it stdlib-only and small.
`python3 plugin/imp.py --dry-run` and `tests/smoke.sh` are the quickest checks.

MIT, see [LICENSE](LICENSE). © 2026 Sergey Sarayev (author).
