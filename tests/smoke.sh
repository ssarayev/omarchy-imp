#!/usr/bin/env bash
# Offline smoke test: compiles, dry-runs with and without a config, checks the
# CLI and the self-refresh validator. Never touches your real config, cache,
# service or Ollama (everything points at a temp dir and a dead Ollama URL).
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d /tmp/imp-smoke.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
export IMP_CONFIG_DIR=$TMP/config IMP_CACHE_DIR=$TMP/cache IMP_OLLAMA=http://127.0.0.1:9
export IMP_PLUGIN_DIR=$TMP/plugin PYTHONDONTWRITEBYTECODE=1
unset IMP_MODEL IMP_DEBUG IMP_LOG_PREFIX IMP_HWMON_DIR JOURNAL_STREAM

pass() { printf 'ok   %s\n' "$*"; }
# expect WHAT CMD...: a check that records a failure and keeps going, so one run
# shows every broken scenario; the run fails at the end if any did.
bad=0
expect() { local what=$1; shift; "$@" || { printf 'FAIL %s\n' "$what"; bad=$((bad + 1)); }; }

python3 -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' \
  "$REPO/plugin/imp.py" "$REPO/bin/imp"
pass "python parses"
for f in "$REPO/install.sh" "$REPO/uninstall.sh" "$REPO/tests/smoke.sh" "$REPO/scripts/leak-scan.sh"; do bash -n "$f"; done
pass "bash -n"
bash "$REPO/scripts/leak-scan.sh"

v=$(python3 -I "$REPO/plugin/imp.py" --version)
[[ $v == "omarchy-imp "* ]]
[[ $(python3 -I "$REPO/bin/imp" --version) == "$v" && $(python3 -I "$REPO/bin/imp" version) == "$v" ]]
pass "--version / imp version"

# One version everywhere: imp.py VERSION is the source of truth.
python3 -I - "$REPO" <<'PY'
import json, re, sys
repo = sys.argv[1]
grab = lambda f: re.search(r'^VERSION = "([^"]+)"', open(f"{repo}/{f}").read(), re.M).group(1)
svc, cli = grab("plugin/imp.py"), grab("bin/imp")
manifest = json.load(open(f"{repo}/manifest.json"))["version"]
assert svc == cli == manifest, f"versions differ: imp.py {svc}, bin/imp {cli}, manifest {manifest}"
assert f"## [{svc}]" in open(f"{repo}/CHANGELOG.md").read(), f"CHANGELOG.md has no [{svc}] section"
PY
pass "imp.py, bin/imp, manifest and CHANGELOG agree on the version"

# Marketplace layout: a valid schemaVersion 1 manifest, the widget and a preview at the root.
python3 -I - "$REPO" <<'PY'
import json, os, re, sys
repo = sys.argv[1]
m = json.load(open(f"{repo}/manifest.json"))
for k in ("schemaVersion", "id", "name", "version", "author", "description", "kinds", "entryPoints"):
    assert m.get(k), f"manifest.json: missing {k}"
assert m["schemaVersion"] == 1, "manifest.json: schemaVersion must be 1"
assert m["id"] == "io.github.ssarayev.imp", f"manifest.json: unexpected id {m['id']!r}"
assert m["kinds"] == ["bar-widget"] and m["entryPoints"] == {"barWidget": "BarWidget.qml"}
assert os.path.isfile(f"{repo}/{m['entryPoints']['barWidget']}"), "entry point missing at the repo root"
assert re.search(rf'^\s*moduleName: "{re.escape(m["id"])}"$', open(f"{repo}/BarWidget.qml").read(), re.M), \
    "BarWidget.qml moduleName differs from the manifest id"
assert open(f"{repo}/preview.png", "rb").read(8) == b"\x89PNG\r\n\x1a\n", "preview.png missing or not a PNG"
assert not os.path.exists(f"{repo}/plugin/manifest.json") and not os.path.exists(f"{repo}/plugin/BarWidget.qml"), \
    "stale plugin/manifest.json or plugin/BarWidget.qml"
PY
pass "marketplace layout: root manifest.json, BarWidget.qml (moduleName = id), preview.png"

# config.example.toml documents exactly the defaults.
python3 -I - "$REPO" <<'PY'
import importlib.util, sys, tomllib
repo = sys.argv[1]
spec = importlib.util.spec_from_file_location("imp_service", f"{repo}/plugin/imp.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
with open(f"{repo}/config/config.example.toml", "rb") as f:
    example = tomllib.load(f)
assert example == m.DEFAULTS, ("config.example.toml and DEFAULTS differ:\n"
    + "\n".join(f"  {k}: example={example.get(k)!r} defaults={m.DEFAULTS.get(k)!r}"
                for k in sorted(set(example) | set(m.DEFAULTS)) if example.get(k) != m.DEFAULTS.get(k)))
assert m.config()["candidates"] == 4 and m.config()["min_score"] == 6
PY
pass "config.example.toml matches DEFAULTS"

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

# Bundled defaults: count, length, and tangent sampling (user fresh.md is exclusive).
python3 -I - "$REPO" "$IMP_CONFIG_DIR" <<'PY'
import importlib.util, os, random, subprocess, sys
from pathlib import Path
repo, conf = Path(sys.argv[1]), Path(sys.argv[2])
text = (repo / "config/context/fresh.default.md").read_text()
facts = []
for line in text.splitlines():
    s = line.strip()
    if not s or s.startswith("#"):
        continue
    if s.startswith("- "):
        s = s[2:].strip()
    facts.append(s)
assert 140 <= len(facts) <= 200, len(facts)
assert len(set(facts)) == len(facts), "duplicate facts"
assert all(1 <= len(f) <= 140 for f in facts), "fact length"
assert all("http://" not in f.lower() and "https://" not in f.lower() and "www." not in f.lower() for f in facts)
ignored = subprocess.run(["git", "check-ignore", "-q", "config/context/fresh.default.md"], cwd=repo)
assert ignored.returncode == 1, "fresh.default.md is ignored by git"

os.environ["IMP_CONFIG_DIR"] = str(conf)
os.environ["IMP_CACHE_DIR"] = str(conf.parent / "cache-defaults")
os.environ["IMP_OLLAMA"] = "http://127.0.0.1:9"
spec = importlib.util.spec_from_file_location("imp_service", repo / "plugin" / "imp.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

# After init, fresh.md is a commented template: no usable body, so defaults apply.
assert m.user_fresh_body() == ""
for pth in (conf / "context").glob("*.md"):
    if pth.name not in ("fresh.md", "fresh.default.md"):
        pth.unlink()
body = m.sample_bundled_fresh(6, 8)
lines = [l[2:].strip() for l in body.splitlines() if l.startswith("- ")]
assert 6 <= len(lines) <= 8, lines
assert all(l in facts for l in lines)
ctx = m.context_files("tangent")
assert ctx.startswith("[fresh]"), ctx
ctx_lines = [l[2:].strip() for l in ctx.splitlines() if l.startswith("- ")]
assert 6 <= len(ctx_lines) <= 8, ctx
assert all(l in facts for l in ctx_lines)

# A real fresh.md is used alone; defaults are not mixed in.
(conf / "context" / "fresh.md").write_text("- UNIQUE_USER_FACT_XYZ about a made-up seed\n")
assert "UNIQUE_USER_FACT_XYZ" in m.user_fresh_body()
random.seed(0)
seen_default = 0
for _ in range(20):
    ctx = m.context_files("tangent")
    assert "UNIQUE_USER_FACT_XYZ" in ctx
    for f in facts:
        if f in ctx:
            seen_default += 1
            break
assert seen_default == 0, "bundled defaults were mixed into a user fresh.md"
print("bundled facts ok", len(facts))
PY
pass "bundled default facts and tangent sampling"

python3 -I "$REPO/bin/imp" refresh-prompt | grep -q 'Never touch'
python3 -I "$REPO/bin/imp" help | grep -q doctor
python3 -I "$REPO/bin/imp" new >/dev/null
[[ -f $IMP_CACHE_DIR/poke ]]
rm -f "$IMP_CACHE_DIR/poke"
pass "imp refresh-prompt / help / new (alias of poke)"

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
assert m.clean("familiar: hi there") == m.clean("line 3: hi there") == "Hi there"
assert m.clean("Ada: hello there.", name="Ada") == "Hello there."
assert m.clean("Ada: hello there.", name="Imp") == "Ada: hello there."
assert m.persona_name("You are Imp, a small familiar.") == "Imp"
assert m.persona_name("You are a small, warm familiar.") is None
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

# Roast was removed from the product. A later commit still had to delete it from the
# README and the example config. Unknown mode names are ignored in code; do not document it.
python3 -I - "$REPO" <<'PY'
import sys
from pathlib import Path
repo = Path(sys.argv[1])
rule = ("That kind was removed; unknown mode names are ignored in code. "
        "Do not document roast in the README or config/config.example.toml.")
for rel in ("README.md", "config/config.example.toml"):
    if "roast" in (repo / rel).read_text(encoding="utf-8").lower():
        raise SystemExit(f"{rel} mentions roast. {rule}")
PY
pass "README and example config do not mention roast"

# The bar icon embeds the "bar" (21x17) sprite and the menu embeds the "large" (25x20) logo;
# both must match assets/imp-sprite.json exactly, and the bar icon is never fractionally scaled.
python3 -I - "$REPO" <<'PY'
import json, re, sys
repo = sys.argv[1]
sprites = json.load(open(f"{repo}/assets/imp-sprite.json"))
bar, large = sprites["bar"], sprites["large"]
qml = open(f"{repo}/BarWidget.qml").read()
assert (bar["width"], bar["height"]) == (21, 17), "assets/imp-sprite.json bar sprite is not 21x17"
assert (large["width"], large["height"]) == (25, 20), "assets/imp-sprite.json large (logo) sprite is not 25x20"
for name, want in (("bar", bar), ("large", large)):
    assert len(want["rows"]) == want["height"] and all(len(r) == want["width"] for r in want["rows"]), \
        f"assets/imp-sprite.json {name} rows do not match its width/height"

def embedded(marker):
    m = re.search(rf"// {marker}:begin\n(.*?)// {marker}:end", qml, re.S)
    assert m, f"{marker}:begin / {marker}:end markers missing in BarWidget.qml"
    return re.findall(r'"([0-9]+)"', m.group(1))

assert embedded("sprite") == bar["rows"], "BarWidget.qml bar sprite rows differ from assets/imp-sprite.json bar"
assert f"spriteWidth: {bar['width']}" in qml and f"spriteHeight: {bar['height']}" in qml
assert embedded("logo-sprite") == large["rows"], "BarWidget.qml logo rows differ from assets/imp-sprite.json large"
assert f"logoWidth: {large['width']}" in qml and f"logoHeight: {large['height']}" in qml
assert "iconShrink" not in qml, "BarWidget.qml still has the fractional iconShrink"
assert not re.search(r"layer\.(enabled|smooth)", qml), "BarWidget.qml still layers the sprite"
PY
pass "widget bar (21x17) and logo (25x20) sprites match assets/imp-sprite.json; no fractional shrink"

# state.json flags, mute expiry, "tell me more" cleanup (all offline)
python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, json, os, sys, time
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
m.MUTE_FILE.write_text("")                                      # mute set before this boot
os.utime(m.MUTE_FILE, (m.boot_time() - 60, m.boot_time() - 60))
m.clear_stale_mute()
assert not m.MUTE_FILE.exists(), "mute from before reboot not cleared"
m.MUTE_FILE.write_text("")                                      # mute set since boot
m.clear_stale_mute()
assert m.MUTE_FILE.exists(), "mute set since boot was cleared"
m.MUTE_FILE.unlink()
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

# Topic memory: keyword extraction, overlap filter, expiry and limits.
python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, json, sys, time
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
kw = m.keywords("Honey found in ancient Egyptian tombs is still edible, 3000 years on!")
assert kw == ["honey", "ancient", "egyptian", "tombs", "edible", "years"], kw
assert m.keywords("It's the 2nd time and it is what it is") == []        # stopwords, numbers, short words
assert m.keywords("The GPU's fans") == ["gpu", "fans"]
assert len(m.keywords("alpha bravo charlie delta echo foxtrot golf hotel")) == 6
topic = {"k": kw, "at": time.time()}
assert m.overlap(["a1", "b1"], []) == (0, 0.0)
assert m.topic_clash(m.keywords("Archaeologists found edible honey in Egyptian tombs"), [topic])
assert not m.topic_clash(m.keywords("Honeybees can recognise human faces"), [topic])   # 0 shared
assert not m.topic_clash(m.keywords("Egyptian cotton has extra long fibres"), [topic])  # 1 shared
assert not m.topic_clash(kw, [])
assert m.similar("the cat sat on the mat", "the cat sat on a mat") and not m.similar("one two", "three four")

now = time.time()
m.OUT_DIR.mkdir(parents=True, exist_ok=True)
m.TOPICS_FILE.write_text(json.dumps([{"k": ["old", "topic"], "at": now - 7 * 3600},
                                     {"k": "not a list", "at": now}, "junk",
                                     {"k": ["fresh", "topic"], "at": now - 60}]))
assert [t["k"] for t in m.load_topics(15, now)] == [["fresh", "topic"]]       # expired + malformed dropped
for i in range(20):
    m.remember_topic(f"Lighthouse number {chr(97 + i)}{chr(97 + i)}{chr(97 + i)} keeps watch", "tangent", 15, now)
items = json.load(open(m.TOPICS_FILE))
assert len(items) == 15 and items[-1]["k"] == ["lighthouse", "number", "ttt", "watch"], items[-1]
m.remember_topic("CPU at 92C, fans are working hard", "status", 15, now)    # status lines aren't topics
m.remember_topic("Something about tides and moons", "tangent", 0, now)     # topic_memory = 0: off
assert len(json.load(open(m.TOPICS_FILE))) == 15
assert m.load_topics(0, now) == []
PY
pass "topic memory: keywords, overlap filter, expiry, limit"

# Judge scores, min_score, forced lines, topic filter (Ollama replaced by a fake).
python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
P = m.parse_scores
assert P("1:7 2:4 3:9", 3) == {1: 7, 2: 4, 3: 9}
assert P("1: 7\n2 = 4\n3) 9/10", 3) == {1: 7, 2: 4, 3: 9}
assert P("Scores:\n1. 6\n2. 8.5", 2) == {1: 6, 2: 8.5}
assert P("1-3, 2->8", 2) == {1: 3, 2: 8}
assert P("7 4 9", 3) == {1: 7, 2: 4, 3: 9}          # bare list in order
assert P("9", 3) == {} and P("", 2) == {} and P("none of them", 2) == {}
assert P("1:7 5:9 2:11", 2) == {1: 7}               # out-of-range index / score dropped
assert P("1:7 1:2", 1) == {1: 7}                    # first wins
good = ["line a", "line b", "line c"]
assert m.pick_best(good, {1: 5, 2: 8, 3: 8}, 6, False) == ("line b", 8)      # ties: earlier wins
assert m.pick_best(good, {1: 3, 2: 5}, 6, False) == (None, 5)                # weak: silent
assert m.pick_best(good, {1: 3, 2: 5}, 6, True) == ("line b", 5)             # forced: best anyway
assert m.pick_best(good, {}, 6, False) == ("line a", None)                   # unscored: first

cands = ("Lighthouses once used whale oil for their lamps\n"
         "Octopuses have three hearts and blue blood inside\n"
         "Saturn would float in a bathtub big enough to hold it\n"
         "Bamboo can grow almost a metre in a single day\n")
replies = []
def fake(model, system, prompt, num_predict, temperature, alive="5m", label=""):
    replies.append(label)
    return cands if "candidates" in label else judge_reply
m.ollama = fake
cfg = m.config()
assert cfg["candidates"] == 4 and cfg["min_score"] == 6 and cfg["topic_memory"] == 15
s = {"time": "Monday 10:00", "part_of_day": "morning", "focus": {"app": "", "title": "", "project": "", "branch": "", "top": ""},
     "song": None, "pages": [], "commits": [], "notes": [], "theme": "", "window_count": 0, "workspace_count": 0,
     "uptime_days": 1, "updates": None, "agents": {}, "sys": None, "temps": {"cpu": None, "gpu": None}}
log = m.DayLog(readonly=True)
judge_reply = "1:4 2:9 3:5 4:6"
line, mode, note = m.generate(cfg, s, log, [], [], forced=False)
assert line.startswith("Octopuses") and note == "score 9", (line, note)
judge_reply = "1:2 2:3 3:5 4:4"
line, mode, note = m.generate(cfg, s, log, [], [], forced=False)
assert line is None and note == "skipped: weak candidates (best 5)", note
line, mode, note = m.generate(cfg, s, log, [], [], forced=True)
assert line.startswith("Saturn") and "below min_score" in note, (line, note)
# a remembered topic knocks out the matching candidate before judging
m.remember_topic("Octopuses really do have three hearts", "tangent", 15)
judge_reply = "1:4 2:9 3:7"
line, mode, note = m.generate({**cfg, "modes": {"tangent": 1}}, s, log, [], [], forced=False)
assert line.startswith("Saturn"), line          # 1 Lighthouses, 2 Saturn, 3 Bamboo after the filter
p = m.line_prompt({**cfg, "modes": {"tangent": 1}}, s, log, [], [])
hint = next(l for l in p["prompt"].splitlines() if l.startswith("Avoid these recent topics: "))
assert hint.endswith("; octopuses three hearts"), hint    # newest last, top 3 keywords each
PY
pass "judge scores, min_score skip, forced best, topic filter"

# Triggers: git branch from .git/HEAD, temperatures from hwmon, alarm hysteresis, focus change, steering.
mkdir -p "$TMP/repo/.git" "$TMP/repo/sub/dir" "$TMP/wt" "$TMP/repo/.git/worktrees/wt" "$TMP/det/.git"
printf 'ref: refs/heads/feature/x\n' >"$TMP/repo/.git/HEAD"
printf 'gitdir: ../repo/.git/worktrees/wt\n' >"$TMP/wt/.git"
printf 'ref: refs/heads/wt-branch\n' >"$TMP/repo/.git/worktrees/wt/HEAD"
printf '0123456789abcdef0123456789abcdef01234567\n' >"$TMP/det/.git/HEAD"
mk_hwmon() { mkdir -p "$TMP/hw/$1"; echo "$2" >"$TMP/hw/$1/name"; }
mk_hwmon hwmon0 acpitz; echo 45000 >"$TMP/hw/hwmon0/temp1_input"
mk_hwmon hwmon1 k10temp; echo 91500 >"$TMP/hw/hwmon1/temp1_input"; echo Tctl >"$TMP/hw/hwmon1/temp1_label"
echo 99000 >"$TMP/hw/hwmon1/temp3_input"; echo Tccd1 >"$TMP/hw/hwmon1/temp3_label"
mk_hwmon hwmon2 amdgpu; echo 70000 >"$TMP/hw/hwmon2/temp1_input"; echo edge >"$TMP/hw/hwmon2/temp1_label"
echo 85000 >"$TMP/hw/hwmon2/temp2_input"; echo junction >"$TMP/hw/hwmon2/temp2_label"
mk_hwmon hwmon3 coretemp; echo 80000 >"$TMP/hw/hwmon3/temp2_input"; echo "Core 0" >"$TMP/hw/hwmon3/temp2_label"
echo 82000 >"$TMP/hw/hwmon3/temp1_input"; echo "Package id 0" >"$TMP/hw/hwmon3/temp1_label"
mk_hwmon hwmon4 nvme; echo 0 >"$TMP/hw/hwmon4/temp1_input"
python3 -I - "$REPO/plugin/imp.py" "$TMP" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
tmp = Path(sys.argv[2])
assert m.git_project(str(tmp / "repo/sub/dir")) == ("repo", "feature/x", str((tmp / "repo").resolve()))
assert m.git_branch(tmp / "wt") == "wt-branch"                 # worktree: gitdir file
assert m.git_branch(tmp / "det") == "detached at 0123456"
assert m.git_project("/nonexistent/path") == ("", "", "")

sensors = m.hwmon_sensors(tmp / "hw")
assert ("nvme", {}) not in sensors and all(n != "nvme" for n, _ in sensors)   # 0 C readings dropped
assert m.cpu_temp(sensors) == 92                                 # k10temp Tctl beats Tccd1 and coretemp
assert m.cpu_temp([s for s in sensors if s[0] != "k10temp"]) == 82   # coretemp Package
assert m.cpu_temp([("cpu_thermal", {"temp1": 61.2})]) == 61
assert m.cpu_temp([("acpitz", {"temp1": 45})]) is None and m.cpu_temp([]) is None
assert m.gpu_temp(sensors) == 70                                 # amdgpu edge
assert m.gpu_temp(sensors, {"gpu": {"temp": 77}}) == 77          # nvidia-smi wins
assert m.temperatures(root=tmp / "missing") == {"cpu": None, "gpu": None}
assert m.status_facts({"cpu": 40, "cpu_temp": 92, "gpu_temp": 70}) == "CPU 40%, 92C; GPU 70C"

a = m.Alarm()
assert a.check(91, 90, 0) and not a.check(95, 90, 10)            # fires once
assert not a.check(86, 90, 20) and not a.check(91, 90, 30)       # 86 is within 5 C: not re-armed
assert not a.check(85, 90, 40) and not a.check(91, 90, 100)      # re-armed at 85, but cooldown
assert a.check(91, 90, 1000)                                     # after 15 min
assert not m.Alarm().check(99, 0, 0) and not m.Alarm().check(None, 90, 0)

def snap(app="", title="", project="", temps=None):
    return {"present": True, "focus": {"app": app, "title": title, "project": project, "branch": "", "top": ""},
            "commits": [], "song": None, "agents": {}, "theme": "", "load": 0.0,
            "temps": temps or {"cpu": 50, "gpu": 50}}
cfg = m.config()
w = m.Watcher(m.DayLog(readonly=True))
assert w.events(snap("firefox", "Some page"), cfg)[0] == [("wake", "you just woke up in the bar")]
assert w.events(snap("foot", "foot: ~/x", "proj"), cfg)[0] == [("project", "the user just opened the proj project")]
ev = w.events(snap("foot", "foot: ~/x", "proj"), cfg)[0]
assert ev and ev[0][0] == "focus" and "firefox to foot (proj project)" in ev[0][1], ev
assert all("Some page" not in t and "~/x" not in t for _, t in ev)    # titles never in reasons
assert w.events(snap("foot", "foot: ~/x", "proj"), cfg)[0] == []
w.events(snap("firefox", "a"), cfg)                                   # one tick of alt-tab ...
assert w.events(snap("foot", "foot: ~/x", "proj"), cfg)[0] == []      # ... is not a focus change
ev = w.events(snap("foot", "make: error 2", "proj", {"cpu": 93, "gpu": 50}), cfg)[0]
assert {k for k, _ in ev} == {"cpu_temp", "build"}, ev
off = {**cfg, "triggers": {**cfg["triggers"], "focus_change": False, "cpu_temp_c": 0}}
w2 = m.Watcher(m.DayLog(readonly=True)); w2.events(snap("a"), off); w2.events(snap("b"), off)
assert w2.events(snap("b", temps={"cpu": 99, "gpu": 1}), off)[0] == []

pending = m.merge_reasons([], [("focus", "to a"), ("commit", "c1")])
pending = m.merge_reasons(pending, [("focus", "to b"), ("cpu_temp", "the CPU just reached 93C")])
assert pending == [("commit", "c1"), ("focus", "to b"), ("cpu_temp", "the CPU just reached 93C")]
s = {"time": "Monday 10:00", "part_of_day": "morning", "focus": snap()["focus"], "song": None, "pages": [],
     "commits": [], "notes": [], "theme": "", "window_count": 0, "workspace_count": 0, "uptime_days": 1,
     "updates": None, "agents": {}, "sys": {"cpu": 80, "cpu_temp": 93}, "temps": {"cpu": 93, "gpu": None}}
log = m.DayLog(readonly=True)
for _ in range(20):
    p = m.line_prompt(cfg, s, log, pending, [])
    assert p["mode"] == "status" and p["steer"] == "cpu_temp" and "CPU 80%, 93C" in p["prompt"]
    assert "This line should be about: the CPU just reached 93C" in p["prompt"]
p = m.line_prompt(cfg, {**s, "sys": None}, log, pending, [])
assert p["mode"] == "nudge"                                          # no stats: a nudge about it
p = m.line_prompt(cfg, s, log, [("build", "a build seems to have failed")], [])
assert p["mode"] == "nudge" and "Never mock the failure" in p["prompt"]
assert m.line_prompt(cfg, s, log, ["the user just came back after 12 minutes away"], [])["mode"] in m.MODES
PY
pass "triggers: git branch, hwmon temps, alarm hysteresis, focus change, steering"

# Privacy: titles are never logged at info level or stored in the day log.
python3 -I - "$REPO/plugin/imp.py" <<'PY'
import contextlib, importlib.util, io, json, sys
from datetime import date
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.OUT_DIR.mkdir(parents=True, exist_ok=True)
old = m.OUT_DIR / f"day-{date.fromordinal(date.today().toordinal() - 2)}.json"
old.write_text(json.dumps({"apps": {"firefox": 60}, "pages": ["Secret tab title"]}))
today = m.OUT_DIR / f"day-{date.today()}.json"
today.write_text(json.dumps({"apps": {}, "pages": ["Another secret"]}))
log = m.DayLog()
log.tick({"present": True, "pages": ["Private page title"], "song": None,
          "focus": {"app": "firefox", "title": "Private window title", "project": "proj", "branch": "main",
                    "top": "/tmp/proj"}}, 10)
log.save()
for f in (old, today):
    text = f.read_text()
    assert "secret" not in text.lower() and "Private" not in text and "pages" not in text, text
assert json.loads(today.read_text())["apps"] == {"firefox": 10}

buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    m.say("info line"); m.dbg("title: Private window title"); m.say("careful", "warning")
out = buf.getvalue()
assert "Private" not in out and "info line" in out and "[warning] careful" in out, out
m._log["debug"] = True
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    m.dbg("now visible\nsecond line")
assert "[debug] now visible" in buf.getvalue() and "[debug] second line" in buf.getvalue()
assert m.debug_enabled({"debug": True}) and not m.debug_enabled({"debug": False})
PY
IMP_LOG_PREFIX=1 python3 -I - "$REPO/plugin/imp.py" <<'PY' >"$TMP/prefixed.txt"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.say("hello"); m.say("uh oh", "warning"); m.say("broken", "err"); m.dbg("hidden")
m._log["debug"] = True; m.dbg("shown")
PY
[[ $(cat "$TMP/prefixed.txt") == $'<6>hello\n<4>uh oh\n<3>broken\n<7>shown' ]]
grep -q '^SyslogIdentifier=imp$' "$REPO/systemd/imp.service"
pass "privacy: no titles in the day log or info logs; journald priority prefixes"

# Cache privacy: under umask 022 the cache dir comes out 0700 and its files 0600,
# and a cache left loose by an older version is tightened when the service starts.
before=$bad
(umask 022
 IMP_CACHE_DIR=$TMP/privcache python3 -I - "$REPO/plugin/imp.py" <<'PY'
import importlib.util, os, stat, sys
spec = importlib.util.spec_from_file_location("imp_service", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
bad = []
def want(p, mode):
    got = stat.S_IMODE(os.lstat(p).st_mode)
    if got != mode:
        bad.append(f"{p.name} is {got:o}, want {mode:o}")
def cache_ok(when):
    want(m.OUT_DIR, 0o700)
    for p in sorted(m.OUT_DIR.iterdir()):
        want(p, 0o600)
    for b in bad:
        print(f"FAIL cache privacy ({when}): {b}")
    return not bad
m.write_state([{"line": "A line", "at": 1, "mode": "tangent"}])
log = m.DayLog()
log.tick({"present": True, "pages": [], "song": None,
          "focus": {"app": "foot", "title": "", "project": "proj", "branch": "main", "top": "/tmp/proj"}}, 10)
log.save()
m.remember_topic("Lighthouses once burned whale oil in their lamps", "tangent", 15)
history = [{"line": "A liked line", "at": 1, "mode": "tangent"}]
m.rate(history, "like")
want(m.CONF_DIR / "liked.md", 0o600)
ok = cache_ok("new files")
m.OUT_DIR.chmod(0o755)                     # what an older version left behind
for p in m.OUT_DIR.iterdir():
    p.chmod(0o644)
bad.clear()
start = getattr(m, "tighten_cache", None)  # the first thing main() does
if start is None:
    print("FAIL cache privacy: no startup step tightens an existing cache")
    sys.exit(1)
start()
sys.exit(0 if cache_ok("after startup") and ok else 1)
PY
) || bad=$((bad + 1))
(umask 022
 IMP_CACHE_DIR=$TMP/privcli python3 -I "$REPO/bin/imp" new >/dev/null
 IMP_CACHE_DIR=$TMP/privcli python3 -I "$REPO/bin/imp" mute 1h >/dev/null)
expect "imp new / mute create a 0700 cache dir" test "$(stat -c %a "$TMP/privcli")" = 700
expect "imp new creates a 0600 poke file" test "$(stat -c %a "$TMP/privcli/poke")" = 600
expect "imp mute creates a 0600 muted file" test "$(stat -c %a "$TMP/privcli/muted")" = 600
expect "imp.service sets UMask=0077" grep -qx 'UMask=0077' "$REPO/systemd/imp.service"
((bad == before)) && pass "cache privacy: 0700 dir, 0600 files under umask 022; loose cache tightened at start"

# imp doctor: never crashes, fails (exit 1) without Ollama/plugin/service, shows TOML error lines.
mkdir -p "$TMP/home"
rc=0; HOME=$TMP/home python3 -I "$REPO/bin/imp" doctor >"$TMP/doctor.txt" 2>&1 || rc=$?
if grep -q Traceback "$TMP/doctor.txt" || ((rc != 1)); then cat "$TMP/doctor.txt" >&2; exit 1; fi
grep -q '^FAIL  Ollama not reachable' "$TMP/doctor.txt"
grep -q '^FAIL  plugin not installed' "$TMP/doctor.txt"
grep -q '^ok    config parses' "$TMP/doctor.txt"
grep -q 'failures$' "$TMP/doctor.txt"
cp "$IMP_CONFIG_DIR/config.toml" "$TMP/config.bak"
printf 'model = "x"\nbogus_key = 1\n[modes]\nroast = 5\n' >"$IMP_CONFIG_DIR/config.toml"
HOME=$TMP/home python3 -I "$REPO/bin/imp" doctor >"$TMP/doctor.txt" 2>&1 || true
grep -q 'unknown config keys.*bogus_key, modes.roast' "$TMP/doctor.txt"
printf 'model = "x"\ngap_seconds = = 3\n' >"$IMP_CONFIG_DIR/config.toml"
HOME=$TMP/home python3 -I "$REPO/bin/imp" doctor >"$TMP/doctor.txt" 2>&1 || true
grep -q '^FAIL  .*does not parse' "$TMP/doctor.txt" && grep -q 'line 2: gap_seconds = = 3' "$TMP/doctor.txt"
if grep -q Traceback "$TMP/doctor.txt"; then cat "$TMP/doctor.txt" >&2; exit 1; fi
cp "$TMP/config.bak" "$IMP_CONFIG_DIR/config.toml"
pass "imp doctor (no crash, exit 1 on failures, TOML error line, unknown keys)"

# install.sh / uninstall.sh in a throwaway HOME: copy install, migration from the old
# plugin id "imp", the marketplace checkout used in place, a foreign "imp" dir left alone.
# systemctl and ollama are stubbed so nothing touches the real user session.
mkdir -p "$TMP/stub"
printf '#!/bin/sh\nexit 0\n' >"$TMP/stub/systemctl"
printf '#!/bin/sh\nexit 1\n' >"$TMP/stub/ollama"
chmod +x "$TMP/stub/systemctl" "$TMP/stub/ollama"
NEW_ID=io.github.ssarayev.imp
inst() {  # inst HOME SCRIPT ARGS...: run an installer script against HOME
  local home=$1 script=$2; shift 2
  env -u IMP_PLUGIN_DIR HOME="$home" PATH="$TMP/stub:$PATH" IMP_CONFIG_DIR="$home/cfg" \
    IMP_UNIT_DIR="$home/units" IMP_BIN_DIR="$home/bin" "$script" --yes "$@"
}
layout() {  # layout HOME FILE: write a shell.json with an old-id widget carrying settings
  mkdir -p "$1/.config/omarchy"
  printf '%s\n' '{"bar": {"layout": {"left": ["clock"], "right": [{"id": "imp", "maxWidth": 500, "screen": "DP-1"}, "tray", "imp"]}}}' \
    >"$1/.config/omarchy/shell.json"
}

# 1. copy install migrating an old "imp" install
H=$TMP/ih1 P=$TMP/ih1/.config/omarchy/plugins
mkdir -p "$P/imp"
cp "$REPO/plugin/imp.py" "$REPO/BarWidget.qml" "$P/imp/"
sed "s/\"$NEW_ID\"/\"imp\"/" "$REPO/manifest.json" >"$P/imp/manifest.json"
layout "$H"
HOME=$H IMP_PLUGIN_DIR= python3 -I "$REPO/bin/imp" doctor >"$TMP/doctor-old.txt" 2>&1 || true
grep -q 'old plugin dir .* is still there' "$TMP/doctor-old.txt"
grep -q 'bar layout still has the old plugin id' "$TMP/doctor-old.txt"
inst "$H" "$REPO/install.sh" --no-service >"$TMP/inst1.txt" 2>&1 || { cat "$TMP/inst1.txt" >&2; exit 1; }
[[ ! -e $P/imp ]]
for f in manifest.json BarWidget.qml imp.py; do cmp -s "$P/$NEW_ID/$f" "$REPO/$( [[ $f == imp.py ]] && echo plugin/)$f"; done
cmp -s "$P/$NEW_ID/fresh.default.md" "$REPO/config/context/fresh.default.md"
grep -qx "ExecStart=/usr/bin/python3 -I $P/$NEW_ID/imp.py" "$H/units/imp.service"
ls "$H/.config/omarchy/shell.json.bak."* >/dev/null
python3 -I - "$H/.config/omarchy/shell.json" "$NEW_ID" <<'PY'
import json, sys
lay = json.load(open(sys.argv[1]))["bar"]["layout"]
ids = [e if isinstance(e, str) else e["id"] for sec in lay.values() for e in sec]
assert "imp" not in ids and ids.count(sys.argv[2]) == 1, lay
assert lay["left"] == ["clock"] and lay["right"] == [{"id": sys.argv[2], "maxWidth": 500, "screen": "DP-1"}, "tray"], lay
PY
inst "$H" "$REPO/install.sh" --no-service --add-widget >/dev/null 2>&1
[[ $(grep -o "$NEW_ID" "$H/.config/omarchy/shell.json" | wc -l) == 1 ]]
inst "$H" "$REPO/uninstall.sh" >/dev/null 2>&1
[[ ! -e $P/$NEW_ID && ! -e $H/units/imp.service && ! -e $H/bin/imp ]]
if grep -q "$NEW_ID" "$H/.config/omarchy/shell.json"; then echo "uninstall left the widget in shell.json" >&2; exit 1; fi

# 2. marketplace checkout (what `omarchy plugin add` clones) installed in place
H=$TMP/ih2 P=$TMP/ih2/.config/omarchy/plugins
mkdir -p "$P/$NEW_ID/.git" "$H/.config/omarchy"
(cd "$REPO" && tar cf - --exclude=.git .) | tar xf - -C "$P/$NEW_ID"
printf '%s\n' '{"bar": {"layout": {"right": ["clock"]}}}' >"$H/.config/omarchy/shell.json"
inst "$H" "$P/$NEW_ID/install.sh" --no-service --add-widget >"$TMP/inst2.txt" 2>&1 || { cat "$TMP/inst2.txt" >&2; exit 1; }
[[ ! -e $P/$NEW_ID/imp.py && -f $P/$NEW_ID/manifest.json && -d $P/$NEW_ID/.git ]]
grep -qx "ExecStart=/usr/bin/python3 -I $P/$NEW_ID/plugin/imp.py" "$H/units/imp.service"
grep -q "\"id\": \"$NEW_ID\"" "$H/.config/omarchy/shell.json"
# ... and from a separate clone: still nothing copied over the checkout
inst "$H" "$REPO/install.sh" --no-service >/dev/null 2>&1
[[ ! -e $P/$NEW_ID/imp.py ]]
grep -qx "ExecStart=/usr/bin/python3 -I $P/$NEW_ID/plugin/imp.py" "$H/units/imp.service"

# 3. someone else's "imp" plugin: neither the dir nor its bar entry is touched
H=$TMP/ih3 P=$TMP/ih3/.config/omarchy/plugins
mkdir -p "$P/imp"
printf '{"id": "imp"}\n' >"$P/imp/manifest.json"
layout "$H"
cp "$H/.config/omarchy/shell.json" "$TMP/shell3.json"
inst "$H" "$REPO/install.sh" --no-service >/dev/null 2>&1
inst "$H" "$REPO/uninstall.sh" >/dev/null 2>&1
[[ -f $P/imp/manifest.json ]]
cmp -s "$H/.config/omarchy/shell.json" "$TMP/shell3.json"
pass "install.sh / uninstall.sh: copy install, \"imp\" migration, in-place checkout, foreign dir kept"

# 4. someone else's launcher and unit: refused (non-zero, nothing installed), left
# byte-for-byte alone by install and uninstall; --force backs them up first.
before=$bad
H=$TMP/ih4
mkdir -p "$H/bin" "$H/units"
printf '#!/bin/sh\necho my own imp\n' >"$H/bin/imp"
printf '[Service]\nExecStart=/usr/bin/true\n' >"$H/units/imp.service"
cp "$H/bin/imp" "$TMP/own-imp"; cp "$H/units/imp.service" "$TMP/own-unit"
rc=0; inst "$H" "$REPO/install.sh" --no-service >"$TMP/inst4.txt" 2>&1 || rc=$?
expect "install refuses a foreign launcher and unit (exit $rc)" test "$rc" -ne 0
expect "install says why it refused" grep -q 'not installed by omarchy-imp' "$TMP/inst4.txt"
expect "a refused install installs nothing" test ! -e "$H/.config/omarchy/plugins/$NEW_ID"
expect "foreign launcher unchanged by install" cmp -s "$H/bin/imp" "$TMP/own-imp"
expect "foreign unit unchanged by install" cmp -s "$H/units/imp.service" "$TMP/own-unit"
rc=0; inst "$H" "$REPO/install.sh" --no-service --dry-run >/dev/null 2>&1 || rc=$?
expect "--dry-run predicts the refusal (exit $rc)" test "$rc" -ne 0
inst "$H" "$REPO/uninstall.sh" >/dev/null 2>&1 || true
expect "foreign launcher unchanged by uninstall" cmp -s "$H/bin/imp" "$TMP/own-imp"
expect "foreign unit unchanged by uninstall" cmp -s "$H/units/imp.service" "$TMP/own-unit"
rc=0; inst "$H" "$REPO/install.sh" --no-service --force >/dev/null 2>&1 || rc=$?
expect "--force installs over foreign files (exit $rc)" test "$rc" -eq 0
expect "--force backs up the launcher" cmp -s "$TMP/own-imp" "$(ls "$H/bin/imp.bak."* 2>/dev/null | head -n1)"
expect "--force backs up the unit" cmp -s "$TMP/own-unit" "$(ls "$H/units/imp.service.bak."* 2>/dev/null | head -n1)"
expect "--force installs the launcher" cmp -s "$H/bin/imp" "$REPO/bin/imp"

# 5. imp.service is a symlink to someone else's file: refused, target untouched.
H=$TMP/ih5
mkdir -p "$H/units"
printf 'precious\n' >"$TMP/victim"
ln -s "$TMP/victim" "$H/units/imp.service"
rc=0; inst "$H" "$REPO/install.sh" --no-service >/dev/null 2>&1 || rc=$?
expect "install refuses a symlinked unit (exit $rc)" test "$rc" -ne 0
expect "symlinked unit target unchanged" test "$(cat "$TMP/victim")" = precious
expect "symlinked unit is still the symlink" test -L "$H/units/imp.service"

# 6. upgrade over an older Imp install (no marker line yet): replaced in place, no
# backups. A launcher symlink to an Imp launcher is replaced, never written through.
H=$TMP/ih6
mkdir -p "$H/bin" "$H/units"
grep -v '^# Managed by omarchy-imp' "$REPO/bin/imp" >"$TMP/dev-imp"
cp "$TMP/dev-imp" "$TMP/dev-imp.orig"
ln -s "$TMP/dev-imp" "$H/bin/imp"
grep -v '^# Managed by omarchy-imp' "$REPO/systemd/imp.service" | sed 's#@IMP_PY@#/old/imp.py#' >"$H/units/imp.service"
rc=0; inst "$H" "$REPO/install.sh" --no-service >"$TMP/inst6.txt" 2>&1 || rc=$?
expect "install upgrades an older Imp launcher and unit (exit $rc)" test "$rc" -eq 0
expect "upgraded launcher is the new one, as a file" cmp -s "$H/bin/imp" "$REPO/bin/imp"
expect "upgraded launcher is no longer the symlink" test ! -L "$H/bin/imp"
expect "the old symlink's target is unchanged" cmp -s "$TMP/dev-imp" "$TMP/dev-imp.orig"
expect "upgraded unit has the new ExecStart" grep -qx "ExecStart=/usr/bin/python3 -I $H/.config/omarchy/plugins/$NEW_ID/imp.py" "$H/units/imp.service"
expect "an upgrade makes no backups" test -z "$(ls "$H/bin" "$H/units" | grep '\.bak\.' || true)"
rc=0; inst "$H" "$REPO/install.sh" --no-service >/dev/null 2>&1 || rc=$?
expect "re-running the installer works (exit $rc)" test "$rc" -eq 0

# 7. --dry-run changes nothing.
H=$TMP/ih7
mkdir -p "$H"
inst "$H" "$REPO/install.sh" --no-service --dry-run >/dev/null 2>&1 || true
expect "--dry-run creates nothing" test -z "$(find "$H" -mindepth 1 -print -quit)"
((bad == before)) && pass "install.sh / uninstall.sh: foreign launcher, unit and symlink refused and kept; --force backs up; older Imp upgraded"

# Optional: qmllint, if installed. Unresolved qs.* / Quickshell imports are expected
# outside the shell, so only a crash or a syntax error fails the test.
QMLLINT=$(command -v qmllint || command -v qmllint6 || command -v /usr/lib/qt6/bin/qmllint || true)
if [[ -n $QMLLINT ]]; then
  rc=0; out=$("$QMLLINT" "$REPO/BarWidget.qml" 2>&1) || rc=$?
  if grep -qiE 'syntax error|expected token|unexpected token' <<<"$out" || ((rc > 1)); then
    printf '%s\n' "$out" >&2; exit 1
  fi
  pass "qmllint (warnings about unresolved imports are fine)"
fi
if ((bad)); then echo "$bad check(s) failed" >&2; exit 1; fi
echo "all good"
