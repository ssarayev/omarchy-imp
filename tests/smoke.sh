#!/usr/bin/env bash
# Offline smoke test: compiles, dry-runs with and without a config, checks the
# CLI and the self-refresh validator. Never touches your real config, cache,
# service or Ollama (everything points at a temp dir and a dead Ollama URL).
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d /tmp/imp-smoke.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
export IMP_CONFIG_DIR=$TMP/config IMP_CACHE_DIR=$TMP/cache IMP_OLLAMA=http://127.0.0.1:9
export PYTHONDONTWRITEBYTECODE=1

pass() { printf 'ok   %s\n' "$*"; }

python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' \
  "$REPO/plugin/imp.py" "$REPO/bin/imp"
pass "python parses"
for f in "$REPO/install.sh" "$REPO/uninstall.sh" "$REPO/tests/smoke.sh"; do bash -n "$f"; done
pass "bash -n"

python3 -I "$REPO/plugin/imp.py" --version | grep -q '^omarchy-imp '
pass "--version"

python3 -I "$REPO/plugin/imp.py" --dry-run >"$TMP/dry1.txt"
grep -q 'built-in fallback' "$TMP/dry1.txt"
pass "--dry-run with no config"

mkdir -p "$IMP_CONFIG_DIR/context"
cp "$REPO/config/config.example.toml" "$IMP_CONFIG_DIR/config.toml"
cp "$REPO/config/persona.md" "$IMP_CONFIG_DIR/"
cp "$REPO/config/context/"*.example.md "$IMP_CONFIG_DIR/context/"
python3 -I "$REPO/plugin/imp.py" --dry-run >"$TMP/dry2.txt"
grep -q 'Imp' "$TMP/dry2.txt"
grep -q 'context:      none' "$TMP/dry2.txt"   # *.example.md are ignored
pass "--dry-run with the example config"

python3 -I "$REPO/bin/imp" init >/dev/null
[[ -f $IMP_CONFIG_DIR/about.md && -f $IMP_CONFIG_DIR/context/fresh.md ]]
python3 -I "$REPO/bin/imp" init | grep -q 'kept'
python3 -I "$REPO/plugin/imp.py" --dry-run | grep -q 'about.md:     yes'
pass "imp init (copies only if missing)"

python3 -I "$REPO/bin/imp" refresh-prompt | grep -q 'Never touch'
python3 -I "$REPO/bin/imp" help | grep -q doctor
pass "imp refresh-prompt / help"

# REFRESH.md must contain the exact prompt from config/refresh-prompt.md
python3 - "$REPO" <<'PY'
import sys
repo = sys.argv[1]
prompt = open(f"{repo}/config/refresh-prompt.md").read().rstrip("\n")
assert prompt in open(f"{repo}/REFRESH.md").read(), "REFRESH.md and config/refresh-prompt.md differ"
PY
pass "REFRESH.md prompt in sync"

python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
seeds = m.validate_seeds('1. "The Eiffel Tower grows in summer heat"\n- **Honey found in tombs was still edible**\n'
                         "see https://example.com for more facts here\n" + "x" * 200 + "\n")
assert seeds == ["The Eiffel Tower grows in summer heat", "Honey found in tombs was still edible"], seeds
assert m.validate_seeds("1. only one good line here") == []
assert m.clean("Imp: hello there!") == "Hello there."
# the retired "roast" kind can never be chosen, and an old config that lists it is harmless
assert "roast" not in m.MODES and set(m.MODES) == {"tangent", "lore", "nudge", "status", "callback"}
old_cfg = {"modes": {"roast": 35, "tangent": 25, "lore": 20, "callback": 10, "nudge": 10}}
assert all(m.choose_mode(old_cfg, []) in m.MODES for _ in range(300))
assert all(m.choose_mode(old_cfg, ["the user just came back after 12 minutes away"]) in m.MODES for _ in range(300))
assert m.choose_mode({"modes": {"roast": 100}}, []) == "tangent"
assert m.status_facts({"cpu": 23.4, "ram_used": 12.1, "ram_total": 30.4,
                       "gpu": {"util": 85, "temp": 72, "power": 150, "vram_used": 9216, "vram_total": 16384}}) \
    == "CPU 23%; RAM 12.1 of 30.4 GB; GPU 85%, 72C, 150 W; VRAM 9.0 of 16.0 GB"
PY
pass "self-refresh validator / clean"
echo "all good"
