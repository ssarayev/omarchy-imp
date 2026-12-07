# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version lives in `plugin/imp.py`
(`VERSION`); `bin/imp` and the root `manifest.json` must match it (`tests/smoke.sh` checks).

## [Unreleased]

### Added
- A bundled set of about 150 neutral, timeless tangent facts (`config/context/fresh.default.md`).
  When `context/fresh.md` is missing, empty or all comments, a random sample of 6-8 of these is
  used for tangent lines. A user `fresh.md` is used as before and is never mixed with the
  defaults. `install.sh` installs the file with the plugin and as a reference copy; `uninstall.sh`
  removes the plugin copy with the plugin dir.
- Neutral starter `about.md`, `interests.md`, `projects.md` and `callbacks.md` on a fresh install
  (and from `imp init`), created only if those files are missing, so the plugin is useful from
  day one without overwriting anything you already wrote.
- `scripts/leak-scan.sh` (also run from `tests/smoke.sh`) fails if personal config files are
  tracked or if tracked files contain personal markers.

### Changed
- New imp face. The bar icon (21x17) and the logo (25x20, also shown at 2x in the click menu) are
  now the same simplified imp head, each re-gridded from new source art at its own size. Both are
  still drawn at whole pixels and neither is a fractional scale of the other; the theme tinting
  (five tones) is unchanged. `assets/imp-sprite.json` and the sprites embedded in `BarWidget.qml`
  carry the new grids.
- Static assets redrawn from the new face: `assets/imp-logo.png` (464x384), `assets/imp.svg`
  (25x20), `assets/imp-bar.svg` (now 21x17, was 16x14), `assets/imp-bar-16.png` (now 21x17, was
  16x14), `assets/imp-bar-128.png` (now 168x136, 21x17 at 8x, was 128x112) and
  `assets/imp-source.jpg`.
- README screenshot (`assets/screenshot.png`) and `preview.png` recaptured from the live
  bar widget with the new icon (tight widget crop).
- README intro: Imp is a familiar that serves by advising, in one short private line
  from a local model. The title line is now "at your service" (was "thinking out loud");
  the earlier "inner monologue" wording is gone.

### Security
- `install.sh` no longer overwrites a `~/.local/bin/imp` or `imp.service` that omarchy-imp did
  not install, and never writes through a symlink there. Imp's own files carry a
  `# Managed by omarchy-imp` line (older Imp files are recognised by their first lines). Any
  other file stops the install before anything is written; `--force` backs it up to
  `NAME.bak.TIMESTAMP` and replaces it. Both files are written to a temp file and renamed into
  place. `uninstall.sh` only stops, disables and removes a unit and launcher that are Imp's.
- The cache (day logs with project names and repo paths, `state.json`, topics) is owner-only:
  the service and `imp` create its directory 0700 and every file 0600 whatever the umask, the
  service tightens a cache left looser by an older version when it starts, and `imp.service`
  sets `UMask=0077`. Files the service writes in the config dir (`liked.md`, `disliked.md`,
  `context/self-fresh.md`) are 0600 too, still readable and editable by you.

## [0.2.1] - 2026-12-01

### Added
- Marketplace layout: the repo root is a valid Omarchy plugin (`manifest.json`, `BarWidget.qml`
  and a `preview.png` of the widget), so `omarchy plugin add
  https://github.com/ssarayev/omarchy-imp.git --enable` works. The service stays in
  `plugin/imp.py`; run `./install.sh` from the clone for the service, CLI and config.
- `install.sh` detects a marketplace clone at the plugin dir and uses it in place: nothing is
  copied over the checkout and the service runs its `plugin/imp.py`.
- Community files: CONTRIBUTING.md, SECURITY.md (private vulnerability reporting),
  CODE_OF_CONDUCT.md (Contributor Covenant 2.1), issue and pull request templates, and
  Dependabot updates for GitHub Actions.
- `tests/smoke.sh` validates the root manifest and preview and runs `install.sh` /
  `uninstall.sh` in a throwaway HOME (copy install, migration, in-place clone, foreign dir).

### Changed
- New permanent plugin id `io.github.ssarayev.imp` (was `imp`). The default plugin dir is now
  `~/.config/omarchy/plugins/io.github.ssarayev.imp` (still overridable with `IMP_PLUGIN_DIR`),
  `BarWidget.qml`'s `moduleName` and `--add-widget` use the new id. Config and cache stay in
  `~/.config/omarchy-imp` and `~/.cache/omarchy-imp`.
- `install.sh` migrates an install under the old id: it renames `imp` bar layout entries to the
  new id (keeping `maxWidth`, `screen` and other settings, dropping a duplicate, backing up
  `shell.json` first) and removes `~/.config/omarchy/plugins/imp` only if it is this plugin. A
  directory under the old id that isn't ours is left alone, along with its bar entry.
- `uninstall.sh` removes the new plugin dir (copy or clone) and any leftover old-id dir and bar
  entry that are ours.
- `imp doctor` checks the new id and plugin dir (copied `imp.py` or a clone's `plugin/imp.py`),
  and warns while an old `imp` plugin dir or bar entry remains.
- The systemd unit template uses `@IMP_PY@` (the service script path) instead of `@PLUGIN_DIR@`.
- The default persona is Imp. Example lore and docs match.
- The installer and `imp doctor` no longer check for a previous familiar service or plugin.
- Speaker-label stripping uses the configured persona's name instead of a hardcoded list.
- The bar icon is a new hand-drawn 21x17 sprite (about 15% smaller than the 25x20 logo), in theme
  colors and drawn at whole pixels with no fractional scaling. The 25x20 sprite remains the logo.
  The pill is sized to the 21x17 icon; the click menu still shows the full 25x20 sprite at 2x.
- LICENSE and the README copyright use the GitHub handle ssarayev.
- A mute now ends at reboot: on start the service removes a `muted` file written before the
  current boot. Restarting only the service or the shell keeps the mute.

### Fixed
- The bar pill sits on whole pixels and the icon is centered inside it, so the padding above the
  horns matches the padding below the chin (it was about 3px above and none below).
- The bar widget now polls until it can resolve its screen, so the `screen` setting works
  reliably on multi-monitor setups (Quickshell does not always notify when `QsWindow.window`
  is set).
- `imp doctor` reports the GPU temperature from nvidia-smi when that works, and only falls
  back to amdgpu hwmon otherwise, with the source labeled correctly.
- `imp new` is accepted as an alias of `imp poke` (the click menu's "New line" already
  called poke).

## [0.2.0] - 2026-11-28

### Added
- Pixel-art imp icon in the bar, drawn from the theme's colors so it follows theme changes live;
  logo and sprite sources in `assets/`.
- Icon states: present, away (dimmed), thinking (soft pulse), muted / quiet hours (faint, line
  hidden) and error (urgent color). `state.json` carries `present`, `quiet`, `muted`,
  `muted_until`, `status`, `version`, `updated` and `more`.
- Click menu: full line, new line, copy, like, dislike, mute 1h / unmute, tell me more.
- "Tell me more": a short, factual explanation of the current line from the local model.
- Timed mute (`imp mute 1h`, `30m`, `45`); the service lifts it by itself.
- Smarter lines: the focused app, window title and git branch (read from `.git/HEAD`, including
  worktrees and detached HEAD) go into the prompt; switching app or project, high CPU/GPU
  temperatures (`[triggers]`, with hysteresis and a 15-minute cooldown) and failing terminal
  commands steer the next line without adding extra ones.
- A judge that scores every candidate 1-10; below `min_score` the turn stays silent (a click still
  shows the best). Default `candidates` is now 4.
- Topic memory (`topics.json`, `topic_memory`): keywords of recent lines are avoided for 6 hours.
- `debug` setting / `IMP_DEBUG=1` for verbose logs.
- Journald priorities on every log line (`imp logs -p warning`), `SyslogIdentifier=imp`.
- `imp doctor` with ok / warn / FAIL lines and a non-zero exit code on failures: config parse
  errors with the offending line, unknown keys, Ollama version, model pulled, optional tools,
  temperature sensors, plugin version, widget placement, systemd unit, state freshness, cache dir
  and presence.
- `imp logs` passes extra arguments to journalctl; `imp version` / `imp --version`.
- CI on GitHub Actions (Python 3.11 and 3.13): compile checks, `bash -n`, `tests/smoke.sh`.
- Every config key documented in `config/config.example.toml`, checked against the defaults.
- This changelog; README logo, privacy note and roadmap.

### Changed
- Privacy: window, tab and terminal titles go only into prompts for the local model. They are
  logged only with debug on (or in `--dry-run`), and the day log no longer stores browser tab
  titles (existing day logs are scrubbed on start).
- Project detection no longer runs `git` to find the repository root or branch.

## [0.1.0] - 2026-11-27

### Added
- Initial release: a systemd user service that writes one short line about a minute apart from a
  local Ollama model, a Quickshell bar widget for Omarchy, the `imp` CLI, install and uninstall
  scripts, and an offline smoke test.

[Unreleased]: https://github.com/ssarayev/omarchy-imp/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/ssarayev/omarchy-imp/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/ssarayev/omarchy-imp/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/ssarayev/omarchy-imp/releases/tag/v0.1.0
