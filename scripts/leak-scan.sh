#!/usr/bin/env bash
# Fail if personal config files are tracked, or if tracked (or untracked,
# non-ignored) files contain personal markers. Safe to run from a checkout;
# used by tests/smoke.sh and before a push. Marker strings are assembled at
# runtime so this file itself does not contain them.
set -euo pipefail
REPO=$(cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO"

fail=0
say() { printf '%s\n' "$*" >&2; }

# Bundled templates (*.example.md, *.default.md) are allowed; real personal files are not.
forbidden_paths=$(git ls-files | python3 -I -c '
import sys
allow_suffix = (".example.md", ".default.md")
# Paths that must never be tracked (real personal files, wherever they sit).
names = {
    "about.md", "config.toml", "liked.md", "disliked.md",
    "fresh.md", "projects.md", "interests.md", "callbacks.md",
    "lore.md", "work.md", "self-fresh.md", "persona.md",
}
# The shipped default persona at config/persona.md is allowed. A stray
# persona.md at the repo root would be a personal file.
allowed = {"config/persona.md"}
bad = []
for line in sys.stdin:
    p = line.strip()
    if not p:
        continue
    base = p.rsplit("/", 1)[-1]
    if p in allowed:
        continue
    if base.endswith(allow_suffix):
        continue
    if base in names:
        bad.append(p)
        continue
    # any context/*.md that is not a template
    parts = p.split("/")
    if "context" in parts and base.endswith(".md"):
        bad.append(p)
if bad:
    print("\n".join(bad))
')
if [[ -n $forbidden_paths ]]; then
  say "leak-scan: personal files are tracked:"
  say "$forbidden_paths"
  fail=1
fi

python3 -I - "$REPO" << 'PY' || fail=1
import os, re, subprocess, sys

repo = sys.argv[1]

def word(*codes):
    return bytes(codes).decode()

# Needles are built from code points so this source stays clean.
given = word(0x53, 0x65, 0x72, 0x67, 0x65, 0x79)
surname = word(0x53, 0x61, 0x72, 0x61, 0x79, 0x65, 0x76)
needles = [
    (re.compile(rf"\b{re.escape(given)}\b(?! {re.escape(surname)})"),
     "given name (not the author line)"),
    (re.compile(rf"\b{re.escape(word(0x4b, 0x61, 0x72, 0x69, 0x6e, 0x65))}\b", re.I),
     "personal name"),
    (re.compile(rf"\b{re.escape(word(0x52, 0x6f, 0x6d, 0x61, 0x6e))}\b"),
     "personal name"),
    (re.compile(word(0x53, 0x61, 0x69, 0x6e, 0x74, 0x2d, 0x4a) + r"[eé]r[oô]me", re.I),
     "place name"),
    (re.compile(word(0x52, 0x45, 0x45, 0x4c) + r"\s*" + word(0x43, 0x4f, 0x48), re.I),
     "organisation"),
    (re.compile(rf"\b{re.escape(word(0x52, 0x61, 0x69, 0x74, 0x65, 0x63))}\b", re.I),
     "organisation"),
    (re.compile(rf"\b{re.escape(word(0x4b, 0x69, 0x6e, 0x6f))}\b"),
     "organisation"),
    (re.compile(rf"\b{re.escape(word(0x4c, 0x69, 0x65, 0x62, 0x68, 0x65, 0x72, 0x72))}\b", re.I),
     "organisation"),
    (re.compile(rf"\b{re.escape(word(0x50, 0x4d, 0x42, 0x4f, 0x4b))}\b", re.I),
     "personal marker"),
    (re.compile(rf"\b{re.escape(word(0x39, 0x38, 0x30, 0x30, 0x58, 0x33, 0x44))}\b", re.I),
     "hardware"),
    (re.compile(rf"\b{re.escape(word(0x35, 0x30, 0x37, 0x30))}\b"),
     "hardware"),
    (re.compile(re.escape(word(0x48, 0x65, 0x72, 0x6d, 0x65, 0x73)), re.I),
     "forbidden name"),
]

paths = []
for args in (["git", "ls-files", "-z"],
             ["git", "ls-files", "-z", "-o", "--exclude-standard"]):
    out = subprocess.check_output(args, cwd=repo)
    paths.extend(p.decode() for p in out.split(b"\0") if p)
seen = set()
paths = [p for p in paths if not (p in seen or seen.add(p))]
hits = []
for rel in paths:
    path = os.path.join(repo, rel)
    try:
        data = open(path, "rb").read(2_000_000)
    except OSError:
        continue
    if b"\0" in data[:4096]:
        continue
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        try:
            text = data.decode("latin-1")
        except Exception:
            continue
    for rx, label in needles:
        for m in rx.finditer(text):
            start = max(0, m.start() - 40)
            end = min(len(text), m.end() + 40)
            ctx = text[start:end].replace("\n", " ")
            hits.append(f"{rel}: {label}: ...{ctx}...")

if hits:
    print("leak-scan: personal markers in tracked files:", file=sys.stderr)
    for h in hits:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
print("ok   leak-scan: no personal files or markers in the index")
PY

if ((fail)); then
  exit 1
fi
exit 0
