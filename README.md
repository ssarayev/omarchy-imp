# omarchy-imp

<p align="center">
  <img src="assets/banner.png" alt="A pixel-art imp sitting on the M of the Omarchy wordmark">
</p>

**Your Omarchy bar's little imp, at your service.**

<p align="center"><img src="assets/screenshot.png" alt="The imp in the Omarchy bar, showing the line &quot;You've been at it a while. Sip some water and roll your shoulders.&quot;" width="1044"></p>

Imp is a familiar devoted to serving you, and it serves by advising: one short line at a time, about once a minute while you're at the computer, it offers a helpful nudge (drink some water, stretch, take a break), a curious tangent, a small observation about the desktop, or a quiet system note. The words come from a local [Ollama](https://ollama.com) model on your own machine, so its advice stays private.

## Features

- **One line at a time**, in the bar, readable over any wallpaper, next to a small pixel-art imp
  drawn in your theme's colors. Hover for the last few lines, click for a menu.
- **Knows what's going on**: focused app, window title, git project and branch, browser tab titles,
  music, today's commits, Obsidian notes edited today (optional), system load and temperatures,
  theme changes, coding-agent usage limits, time away. Each signal can be turned off.
- **Context-aware**: switching to another app or project, a CPU or GPU running hot, or a failing
  command in the focused terminal steers the *next* line's topic, without adding extra lines.
- **Five kinds of line** with weights you set: tangent (true facts), lore, nudge, status (system numbers), callback.
- **Picky**: writes four candidates, filters out dull or repetitive ones, has the model score each
  1-10, and stays silent rather than show a weak line.
- **Doesn't repeat itself**: remembers the topics of recent lines for a few hours and avoids them.
- **Private by default**: everything stays local; window titles never reach the logs or disk.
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

The plugin id is `io.github.ssarayev.imp`. There are two ways in; both end with `./install.sh`.

### From the Omarchy plugin manager

```bash
omarchy plugin add https://github.com/ssarayev/omarchy-imp.git --enable
cd ~/.config/omarchy/plugins/io.github.ssarayev.imp
./install.sh                   # the service, the imp command and a starter config
ollama pull gemma3:12b         # the installer offers this if the model is missing
imp init                       # creates about.md + context/*.md from the examples
imp doctor
```

`omarchy plugin add` only clones the repo and enables the bar widget; it never runs install
scripts. On its own the widget has nothing to show: the lines come from `imp.service`, a systemd
user service that talks to your local Ollama model. Running `./install.sh` from that clone adds
the service, the `imp` command and the config. It uses the clone in place (nothing is copied over
it), and the service runs the clone's `plugin/imp.py`.

### From a git clone

```bash
git clone https://github.com/ssarayev/omarchy-imp.git
cd omarchy-imp
./install.sh --add-widget      # or ./install.sh and add the widget yourself
ollama pull gemma3:12b         # the installer offers this if the model is missing
imp init                       # creates about.md + context/*.md from the examples
imp doctor
```

`install.sh` is user-level only (no sudo) and safe to re-run for upgrades. It copies the plugin
(`manifest.json`, `BarWidget.qml`, `plugin/imp.py`) to
`~/.config/omarchy/plugins/io.github.ssarayev.imp`, the `imp` command to `~/.local/bin`, a starter
config to `~/.config/omarchy-imp` (never overwriting yours), and enables `imp.service` (systemd
user unit). Flags: `--add-widget`, `--no-service`, `--model NAME`, `--pull`, `--yes`, `--dry-run`.
Paths can be overridden with `IMP_CONFIG_DIR`, `IMP_PLUGIN_DIR`, `IMP_UNIT_DIR`, `IMP_BIN_DIR`.

Without `--add-widget`, add the widget in the bar settings, or put
`{"id": "io.github.ssarayev.imp"}` into `bar.layout.right` in `~/.config/omarchy/shell.json`.
If it doesn't appear, reload the shell with `omarchy restart shell`.

**Upgrading from 0.2.0 or earlier**, where the plugin id was `imp`: re-run `./install.sh`. It
moves the plugin to the new directory, renames the bar entry to the new id (keeping its
settings; `shell.json` is backed up first) and removes the old `~/.config/omarchy/plugins/imp`
if it is this plugin. `imp doctor` warns while anything under the old id is left.

### Uninstall

`./uninstall.sh` stops the service and removes it, the plugin directory (a copy or the
`omarchy plugin add` clone), the `imp` command and the bar entry, including any leftover from the
old `imp` id. It keeps your config and cache; `--purge-config` deletes them too.

## Configure

Everything lives in `~/.config/omarchy-imp/` and is picked up live, no restart needed.
Lines starting with `#` are ignored; files named `*.example.md` and `*.default.md` are templates
or bundled defaults and are ignored as your own context.

| File | What it is |
|---|---|
| `config.toml` | model, cadence, quiet hours, candidates, scoring, topic memory, debug, line weights, signals, triggers, refresh (every key is documented in [`config/config.example.toml`](config/config.example.toml)) |
| `persona.md` | who the imp is and how it talks (default: Imp) |
| `about.md` | who you are, so the imp can be useful (first ~15 lines used) |
| `context/*.md` | short notes: `projects`, `interests`, `callbacks`, `lore`, ... one or two per line (first ~12 lines each) |
| `context/fresh.md` | true tangent seeds, meant to be replaced regularly by your coding agent. Until you write this file (or if it is only comments), tangents use a small random sample from a bundled set of neutral facts (`fresh.default.md`). Your own `fresh.md` is used instead and is never mixed with that set |
| `liked.md` | lines you liked; used as examples of your taste |
| `disliked.md` | lines you hated; similar lines are filtered out |

`./install.sh` and `imp init` will create starter `about.md`, `interests.md`, `projects.md` and
`callbacks.md` only if those files are missing, so a fresh install is useful from day one. Edit
them when you want the imp to know you; they are never overwritten. You do not have to write a
`fresh.md` for tangents to have something true to go on.

The main settings in `config.toml` (defaults shown):

| Key | Default | What it does |
|---|---|---|
| `model` | `"gemma3:12b"` | the Ollama model |
| `gap_seconds` | `60` | one attempt this often while you're present |
| `quiet_start` / `quiet_end` | `2` / `8` | no automatic lines between these hours |
| `candidates` | `4` | lines written per attempt (1-8) |
| `min_score` | `6` | below this judge score (1-10) the turn stays silent; a click shows the best anyway |
| `topic_memory` | `15` | recent topics remembered (6 h) and avoided; `0` turns it off |
| `debug` | `false` | log titles, prompts and raw replies (also `IMP_DEBUG=1`) |
| `[modes]` | see file | weights of the five kinds of line |
| `[signals]` | all on except Obsidian | what the imp may look at |
| `[triggers]` | `focus_change = true`, `cpu_temp_c = 90`, `gpu_temp_c = 83`, `build_errors = true` | what steers the next line; a temperature of `0` turns that alert off |
| `[refresh]` | off | optional self-refresh of tangent seeds |

Environment: `IMP_MODEL` (model if `config.toml` doesn't set one), `IMP_OLLAMA` (default
`http://127.0.0.1:11434`), `IMP_CONFIG_DIR`, `IMP_CACHE_DIR` (also respected by the widget),
`IMP_DEBUG=1` (debug logging).

Widget settings (in the bar's widget settings / `shell.json`): `maxWidth` (640), `screen`
("" = all screens, otherwise a substring of the monitor name, model or manufacturer), `pillOpacity`
(0.78), `idleSeconds` (300), `iconScale` (1, the 21x17 icon that fits a typical 26px Omarchy bar; 2
doubles the cell size to 42x34 for taller bars and is capped so it never overflows the bar; the
15% smaller size is in the sprite itself, so 2 is also 15% smaller than a 2x 25x20 would be), `iconColor`
(`"accent"`, or `"foreground"` to draw the imp in the header's text color).

## Bar controls

| Action | Effect |
|---|---|
| Click | open / close the menu |
| Middle-click | like: a brief glow, the line goes to `liked.md` and becomes an example |
| Shift-click | never again: goes to `disliked.md`, the line is replaced |
| Right-click | mute / unmute (until you unmute or reboot) |
| Hover | the last few lines |

The menu shows the full current line and how long ago it was said, plus:

| Button | Effect |
|---|---|
| New line | ask for a new line now |
| Copy | copy the line to the clipboard (`wl-copy`) |
| Like / Dislike | same as middle-click / shift-click |
| Mute 1h / Unmute | silence the imp for an hour, or lift any mute |
| Tell me more | a 2-4 sentence explanation of the line from the local model, shown in the menu |

The same from a terminal: `imp poke` (or `imp new`), `imp like`, `imp dislike`, `imp more`, `imp mute`,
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
- **The icon.** A 21x17 pixel-art imp, embedded in the widget and drawn at whole pixels (1 device
  pixel per cell at the default scale). The bar icon and the 25x20 logo are the same simplified
  imp head, each re-gridded from the source art at its own size (21x17 for the bar, 25x20 for the
  logo and click menu), so both stay on whole pixels and neither is a fractional scale of the
  other. Its five
  tones come from the same colors the header uses, so it follows theme changes live: the base is
  the theme accent; the light tone mixes in the bar text color; the dark and shade tones mix in
  the bar background; the eyes and mouth are the bar background itself. The source pixels live in
  `assets/imp-sprite.json` (the `bar` entry; `large` is the 25x20 logo, also shown in the click
  menu); `tests/smoke.sh` checks the widget's copies match.
- **Mute.** The `muted` file being present means muted. Empty means until you unmute; a unix
  timestamp means until then, after which the service removes the file by itself. Any mute ends at
  reboot: on start the service removes a `muted` file older than the boot time (restarting just
  the service or the shell keeps it).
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
  minutes gets a welcome-back line sooner. Nothing else adds attempts.
- **Context.** The prompt describes the focused window (app class and title, from
  `hyprctl activewindow -j`), and for a terminal inside a git checkout the project and branch
  ("on branch X"). The branch is read straight from `.git/HEAD` (worktrees and `gitdir:` files
  included, detached HEADs shown as "detached at abc1234"), without running git.
- **Triggers.** Changes are queued as reasons for the next scheduled attempt:
  - switching to another app or project (once it has stayed focused for two ticks, so alt-tab
    doesn't count) is mentioned so the line can connect to it;
  - the CPU temperature (`/sys/class/hwmon`: k10temp Tctl/Tdie, coretemp Package, or the hottest
    CPU sensor) reaching `cpu_temp_c`, or the GPU (nvidia-smi, else amdgpu's edge sensor)
    reaching `gpu_temp_c`, makes the next line a calm status note about it. Each alert re-arms
    only after cooling 5 C below the mark and fires at most once per 15 minutes;
  - a focused terminal whose title says "error" or "failed" makes the next line a short,
    encouraging nudge (cheap and approximate: it only sees what the shell puts in the title).
- **Line modes.** Each attempt picks a kind by weight: tangent 35, lore 20, nudge 20, status 15,
  callback 10, unless a trigger steers it.
- **Candidates, filter, score.** The model writes `candidates` (4) lines; too long, questions,
  stat recitals, anything similar to recent or disliked lines, and anything on a recently
  covered topic are dropped. A second short call scores each survivor 1-10 (`1:7 2:4 ...`,
  parsed leniently). If the best is below `min_score` (6) the imp stays silent this turn and logs
  `skipped: weak candidates (best N)`. A click on "New line" shows the best candidate anyway.
- **Topic memory.** For each shown line a few content keywords (lowercase, no stopwords) go to
  `~/.cache/omarchy-imp/topics.json`, at most `topic_memory` (15) entries, each kept 6 hours. The
  prompt asks the model to avoid them, and candidates that overlap strongly are dropped. Status
  lines aren't remembered as topics.
- **Rating loop.** Liked lines become examples, disliked lines become filters.
- **Rotating context.** One or two context files go into each prompt (lore for lore lines, callbacks
  for callbacks, fresh/self-fresh for tangents), so prompts stay short and lines vary.
- A day log (`day-*.json`: app classes, projects, songs, breaks) gives it callbacks across the day.
- **Logs.** Plain stdout, captured by journald, with a priority on every line (`<6>` info,
  `<4>` warning, `<3>` error, `<7>` debug), so `imp logs -p warning` shows only problems.
  `state.json` is rewritten at least once a minute as a heartbeat that `imp doctor` checks.

`python3 ~/.config/omarchy/plugins/io.github.ssarayev.imp/imp.py --dry-run` (or `.../plugin/imp.py`
for an `omarchy plugin add` clone) prints what the imp sees (temperatures,
triggers, remembered topics) and the exact prompts it would send, without calling Ollama or
writing anything. `--once` generates a single line and exits.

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

**Everything stays on your machine.** The imp has no telemetry, no accounts and no cloud calls.
Its only network traffic is HTTP to your local Ollama (`IMP_OLLAMA`, default
`http://127.0.0.1:11434`). If you point that at another machine, prompts go there instead.

**What it reads**, each time it looks (every 10 seconds):

| Signal | Source | Turn it off |
|---|---|---|
| Focused app class and window title, open window count | `hyprctl` | no setting; titles only ever go into the local prompt |
| Browser tab titles | `hyprctl clients` | `[signals] browser_titles = false` |
| Song and artist ("Song • Artist" titles) | `hyprctl clients` | `[signals] music = false` |
| Git project and branch of a focused terminal | `.git/HEAD` | not separately; it follows the focused window |
| Today's commit messages | `git log` in repos you opened (and `extra_repos`) | `[signals] git_commits = false` |
| Titles of Obsidian notes edited today | your vault | off by default (`obsidian_notes`) |
| CPU, RAM, GPU usage and temperatures | `/proc`, `/sys/class/hwmon`, `nvidia-smi` | `[signals] system_stats = false`; temperature alerts: `[triggers] cpu_temp_c = 0`, `gpu_temp_c = 0` |
| Whether audio/video is playing | `pactl`, MPRIS via `busctl` | not separately (it only decides presence) |
| Coding-agent usage, theme name, pending updates | Omarchy's state files, `checkupdates` | not separately |

Focus-change and build-error hints can be turned off with `[triggers] focus_change = false` and
`build_errors = false`.

**What it stores**, all in `~/.cache/omarchy-imp/`:

- `state.json`: the current line, the last 12 lines, the last "tell me more" answer and status flags.
- `day-YYYY-MM-DD.json`: time per app class, time per project name and the project's path (to
  read today's commits), song names (only with the music signal on), theme changes and break
  lengths. **No window, tab or terminal titles.** Kept for 7 days, then deleted. (0.1.0 also
  stored browser tab titles here; 0.2.0 removes them from existing logs on start.)
- `topics.json`: a few keywords of each recently shown line, kept for 6 hours.
- Your ratings go to `liked.md` / `disliked.md` in the config dir.

**What it logs** (journald, `imp logs`): app classes, project names, line modes, reason kinds
(e.g. `focus, cpu_temp`), every Ollama call, the generated lines and errors. **Window, tab and
terminal titles, prompts and raw model replies are never logged**, except with `debug = true` in
`config.toml`, `IMP_DEBUG=1`, or when you run `imp.py --dry-run` yourself (which prints to your
terminal and writes nothing).

Don't commit your personal files (`about.md`, `context/*.md` other than `*.example.md` and
`*.default.md`, `liked.md`, `disliked.md`, `config.toml`) if you fork this repo; `.gitignore`
covers them, and `scripts/leak-scan.sh` (also run from `tests/smoke.sh`) fails if they sneak in.

## Troubleshooting

- **Start with `imp doctor`**: `ok` / `warn` / `FAIL` lines for Python, the config (parse errors
  with the offending line, unknown keys), Ollama and its version, the model, optional tools,
  temperature sensors, the plugin version, the widget, the systemd unit, `state.json` freshness,
  the cache dir and the current presence state. It exits non-zero if anything fails.
- **Logs**: `imp logs` (`journalctl --user -u imp -f -o cat`); extra arguments go to journalctl,
  e.g. `imp logs -p warning` for problems only. Every Ollama call and every line is logged; set
  `debug = true` to also see prompts and titles.
- **Version**: `imp version` (also `imp --version`); see [CHANGELOG.md](CHANGELOG.md).
- **Widget not showing**: check it's in the bar layout (`imp doctor`), the `screen` widget setting
  is empty or matches your monitor, then `omarchy restart shell`.
- **The imp turns the urgent color / "error: ollama unreachable"**: Ollama isn't running (`systemctl enable --now ollama`).
  The imp retries with backoff and recovers by itself.
- **Empty or no lines with a thinking model**: make sure your Ollama is recent enough to honour
  `think: false`, or use a non-reasoning model.
- **It's quiet**: it stays silent when no candidate is good enough (`skipped: weak candidates` in
  the log; lower `min_score` if it happens a lot), when you're away, muted, or in quiet hours.
  Click it and choose "New line" to force one.

## Roadmap

Done in 0.2.0 (see [CHANGELOG.md](CHANGELOG.md)):

- [x] Pixel imp icon that follows the theme, icon states, click menu, "tell me more"
- [x] Context-aware triggers: active window, git branch, high temperatures, failing terminal commands
- [x] More candidates scored by a judge, silence instead of weak lines, topic memory
- [x] Privacy-aware logging and an explicit privacy note
- [x] Documented config defaults, `imp doctor` health checks, journald priorities
- [x] Version in one place, a changelog, a logo, a screenshot, CI running `tests/smoke.sh`

Still to do:

- [ ] Listing on plugins.omarchy.org (the repo already has the marketplace layout)
- [ ] AUR package
- [ ] Tagged release on GitHub
- [ ] Demo GIF
- [ ] Persona packs (alternative personas to choose from)
- [ ] Support for other bars and compositors (e.g. Waybar, other Wayland compositors)

## Contributing / License

Issues and pull requests are welcome; keep it stdlib-only and small. See
[CONTRIBUTING.md](CONTRIBUTING.md), [SECURITY.md](SECURITY.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md).

The repo root is the Omarchy plugin (`manifest.json`, `BarWidget.qml`, `preview.png`); the
service lives in `plugin/imp.py`. `python3 plugin/imp.py --dry-run` and `bash tests/smoke.sh` are
the quickest checks; CI runs the smoke test on Python 3.11 and 3.13. When you add a config key,
add it to `DEFAULTS` in `plugin/imp.py` and document it in `config/config.example.toml` (the smoke
test compares the two).

MIT, see [LICENSE](LICENSE). © 2026 ssarayev.
