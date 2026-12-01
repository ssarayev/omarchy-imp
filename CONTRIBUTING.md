# Contributing to omarchy-imp

Thanks for helping. Bug reports, ideas and pull requests are all welcome. Please follow the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Layout

- `manifest.json`, `BarWidget.qml`, `preview.png` at the repo root: the Omarchy plugin
  (plugin id `io.github.ssarayev.imp`). `omarchy plugin add` clones the repo and reads these.
- `plugin/imp.py`: the systemd user service that watches the desktop and talks to Ollama.
- `bin/imp`: the command-line tool (`imp doctor`, `imp poke`, ...).
- `install.sh` / `uninstall.sh`: user-level installer and uninstaller.
- `config/`: templates copied to `~/.config/omarchy-imp`.
- `tests/smoke.sh`: the offline test suite.

Keep it stdlib-only Python 3.11+ and small.

## Opening a pull request

1. Fork the repository on GitHub and clone your fork.
2. Create a branch: `git checkout -b my-change`.
3. Make your change. When you add a config key, add it to `DEFAULTS` in `plugin/imp.py` and
   document it in `config/config.example.toml` (the smoke test compares the two).
4. Run the tests (below) and make sure they pass.
5. Add an entry under `## [Unreleased]` in `CHANGELOG.md`.
6. Push the branch to your fork and open a pull request against `main`. The template has a short
   checklist.

## Tests

```bash
bash tests/smoke.sh
```

The smoke test is offline: it needs no Ollama, GPU, Hyprland or display. It points everything at a
temp dir and a dead Ollama URL, and stubs `systemctl`, so it never touches your config, cache,
service or bar. CI runs the same test on Python 3.11 and 3.13, plus:

```bash
python3 -m py_compile plugin/imp.py
python3 -c 'import py_compile; py_compile.compile("bin/imp", cfile="/tmp/imp-cli.pyc", doraise=True)'
for f in install.sh uninstall.sh tests/*.sh; do bash -n "$f"; done
```

`python3 plugin/imp.py --dry-run` prints what the service sees and the prompts it would send,
without calling Ollama or writing anything.

## Versions and the changelog

- `VERSION` in `plugin/imp.py` is the source of truth. `VERSION` in `bin/imp` and `version` in the
  root `manifest.json` must match it; `tests/smoke.sh` fails otherwise.
- Every user-visible change gets a line under `## [Unreleased]` in `CHANGELOG.md`
  ([Keep a Changelog](https://keepachangelog.com/en/1.1.0/) style).
- Don't bump the version in a pull request. Releases are cut by the maintainer, who moves the
  Unreleased entries into a new version section and bumps all three files together.

## Privacy

Never commit personal files (`about.md`, `context/*.md`, `liked.md`, `disliked.md`,
`config.toml`), secrets, or personal details such as names, email addresses or home-directory
paths in examples, tests or logs. `.gitignore` covers the personal config files.

## Security issues

Please don't open a public issue for a vulnerability. See [SECURITY.md](SECURITY.md).
