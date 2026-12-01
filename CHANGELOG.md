# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version lives in `plugin/imp.py`
(`VERSION`); `bin/imp` and `plugin/manifest.json` must match it (`tests/smoke.sh` checks).

## [Unreleased]

### Changed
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

[Unreleased]: https://github.com/ssarayev/omarchy-imp/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/ssarayev/omarchy-imp/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/ssarayev/omarchy-imp/releases/tag/v0.1.0
