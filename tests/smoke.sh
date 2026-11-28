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

# The widget embeds the "bar" sprite; it must match assets/imp-sprite.json exactly.
python3 -I - "$REPO" <<'PY'
import json, re, sys
repo = sys.argv[1]
want = json.load(open(f"{repo}/assets/imp-sprite.json"))["bar"]
qml = open(f"{repo}/plugin/BarWidget.qml").read()
m = re.search(r"// sprite:begin\n(.*?)// sprite:end", qml, re.S)
assert m, "sprite:begin / sprite:end markers missing in BarWidget.qml"
rows = re.findall(r'"([0-9]+)"', m.group(1))
assert rows == want["rows"], "BarWidget.qml sprite rows differ from assets/imp-sprite.json"
assert len(rows) == want["height"] and all(len(r) == want["width"] for r in rows)
assert f"spriteWidth: {want['width']}" in qml and f"spriteHeight: {want['height']}" in qml
PY
pass "widget sprite matches assets/imp-sprite.json"

# state.json flags, mute expiry, "tell me more" cleanup (all offline)
python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, json, sys, time
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
now = 1_800_000_000
assert m.parse_mute("", now) == (True, 0)                       # old touch-to-mute file
assert m.parse_mute("  \n", now) == (True, 0)
assert m.parse_mute(str(now + 3600), now) == (True, now + 3600)
assert m.parse_mute(f"{now + 60}.5\n", now) == (True, now + 60)
assert m.parse_mute(str(now - 1), now) == (False, 0)             # expired
assert m.parse_mute("nan", now) == (False, 0)
assert m.parse_mute("garbage", now) == (True, 0)

m.OUT_DIR.mkdir(parents=True, exist_ok=True)
m.MUTE_FILE.write_text(str(int(time.time()) - 5))
assert m.mute_state() == (False, 0) and not m.MUTE_FILE.exists(), "expired mute file not removed"
until = int(time.time()) + 600
m.MUTE_FILE.write_text(str(until))
m._run.update(present=False, quiet=True, more={"for": "A line", "text": "More.", "at": 1})
m.write_state([{"line": "A line", "at": 1, "mode": "tangent"}])
st = json.load(open(m.STATE_FILE))
for k in ("present", "quiet", "muted", "muted_until", "status", "version", "more", "line", "history"):
    assert k in st, f"state.json lacks {k}"
assert st["present"] is False and st["quiet"] is True and st["muted"] is True
assert st["muted_until"] == until and st["status"] == "ok" and st["version"] == m.VERSION
assert m.state_flags() == m._run["flags"]
m.thinking([])
assert json.load(open(m.STATE_FILE))["status"] == "thinking"
assert m.load_more() == {"for": "A line", "text": "More.", "at": 1}
m.MUTE_FILE.unlink()

out = m.clean_more("**Honey** keeps for ages!  It is acidic and low in water. Want more?\nBees add enzymes. "
                   "That helps too. A fifth sentence.")
assert out == "Honey keeps for ages. It is acidic and low in water. Bees add enzymes. That helps too.", out
assert len(m.clean_more("word " * 400)) <= m.MORE_LEN
system, prompt = m.more_prompt(m.config(), "A line", "tangent")
assert "I'm not sure" in system and "A line" in prompt and "tease" in system
PY
pass "state.json flags / mute expiry / tell me more"

# imp mute 1h writes a future timestamp; plain mute writes an empty file; bad input fails
before=$(date +%s)
python3 -I "$REPO/bin/imp" mute 1h >/dev/null
ts=$(cat "$IMP_CACHE_DIR/muted")
[[ $ts =~ ^[0-9]+$ ]] && (( ts >= before + 3600 && ts <= before + 3610 ))
python3 -I "$REPO/bin/imp" status | grep -q 'muted:      yes until'
python3 -I "$REPO/bin/imp" mute 30m >/dev/null
ts=$(cat "$IMP_CACHE_DIR/muted"); (( ts >= before + 1800 && ts <= before + 1810 ))
python3 -I "$REPO/bin/imp" mute 45 >/dev/null
ts=$(cat "$IMP_CACHE_DIR/muted"); (( ts >= before + 2700 && ts <= before + 2710 ))
python3 -I "$REPO/bin/imp" mute >/dev/null
[[ -f $IMP_CACHE_DIR/muted && ! -s $IMP_CACHE_DIR/muted ]]
if python3 -I "$REPO/bin/imp" mute soon 2>/dev/null; then echo "imp mute soon should fail" >&2; exit 1; fi
python3 -I "$REPO/bin/imp" unmute >/dev/null
[[ ! -e $IMP_CACHE_DIR/muted ]]
python3 -I "$REPO/plugin/imp.py" --dry-run | grep -q 'muted: False'
pass "imp mute 1h / 30m / 45 / unmute"

# Optional: qmllint, if installed. Unresolved qs.* / Quickshell imports are expected
# outside the shell, so only a crash or a syntax error fails the test.
QMLLINT=$(command -v qmllint || command -v qmllint6 || command -v /usr/lib/qt6/bin/qmllint || true)
if [[ -n $QMLLINT ]]; then
  rc=0; out=$("$QMLLINT" "$REPO/plugin/BarWidget.qml" 2>&1) || rc=$?
  if grep -qiE 'syntax error|expected token|unexpected token' <<<"$out" || ((rc > 1)); then
    printf '%s\n' "$out" >&2; exit 1
  fi
  pass "qmllint (warnings about unresolved imports are fine)"
fi
echo "all good"
