## What and why

<!-- What does this change, and why? Link an issue if there is one. -->

## Checklist

- [ ] `bash tests/smoke.sh` passes (offline; no Ollama, GPU or display needed)
- [ ] User-visible changes have an entry under `## [Unreleased]` in `CHANGELOG.md`
- [ ] The version is not bumped (`VERSION` in `plugin/imp.py` is the source of truth; `bin/imp`
      and the root `manifest.json` must match it, and releases bump all three together)
- [ ] New config keys are in `DEFAULTS` in `plugin/imp.py` and documented in
      `config/config.example.toml`
- [ ] Still stdlib-only Python, local-only (no new network calls)
- [ ] No secrets, tokens or personal data (names, email addresses, home-directory paths, window
      titles, personal config or context files) in code, tests, docs or screenshots
