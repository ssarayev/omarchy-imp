#!/usr/bin/env python3
"""Imp, a small familiar that lives in the Omarchy bar.

It watches the desktop (focused app and project, music, what you're reading,
today's commits and notes, agent limits, system usage, time away) and keeps a
log of the day. Every gap_seconds (about a minute) while you're present it
picks a kind of line (tangent, lore, nudge, status, callback), asks a local
Ollama model for a few candidates, throws out the dull ones, lets the model
pick the best (or stay silent), and writes it for the bar widget. Coming back
after a notable absence gets a welcome-back line without waiting for the gap.

Presence: you're present if you touched the keyboard/mouse recently (no idle
file) OR audio/video is actually playing (an uncorked PipeWire/Pulse stream
via pactl, or an MPRIS player reporting Playing). Watching a film hands-off
counts as present. While away (idle and nothing playing) the imp never calls
Ollama: no lines, no warm-up, and the model is unloaded (keep_alive 0) once on
the transition so the VRAM is free. Same when quiet hours start or on mute.
A manual poke still forces one line; the model is unloaded again right after.

Everything you'd want to change lives in ~/.config/omarchy-imp/
(IMP_CONFIG_DIR, or $XDG_CONFIG_HOME/omarchy-imp):
  config.toml     model, cadence (gap_seconds), quiet hours, line kinds, signals
  persona.md      the imp's personality and voice (default: Imp)
  about.md        who you are
  context/*.md    short context files; one or two are used per line
  liked.md        lines you liked (middle-click); used as examples
  disliked.md     lines you hated (shift-click); avoided
Files named *.example.md are templates and are ignored. A bundled
  context/fresh.default.md is used for tangent seeds only when the user has
  no fresh.md, or that file is empty or all comments; a real fresh.md is
  never mixed with the defaults.

Runtime files in ~/.cache/omarchy-imp/ (IMP_CACHE_DIR, or $XDG_CACHE_HOME/omarchy-imp):
  state.json      latest line + history + flags (present, quiet, muted,
                  muted_until, status, more); the widget reads it
  day-*.json      the day log (kept for 7 days): app classes, project names,
                  songs (if the music signal is on), breaks; never window titles
  topics.json     keywords of recently shown lines (6 h, topic_memory entries)
  poke            touch for a new line now
  more            touch to ask for a longer explanation of the current line
  muted           while it exists, the imp stays silent; empty = until unmuted,
                  a unix timestamp = until then (the file is removed on expiry)
  idle            written by the widget after 5 min without input (away only
                  if nothing is playing either)
  like / dislike  written by the widget to rate the current line
  self-refresh-at timestamp of the last self-refresh (if enabled)

Privacy: window, tab and terminal titles only go into prompts for the local
model. The journal gets app classes, project names, modes and generated lines;
titles and prompts only with debug on (`debug = true`, IMP_DEBUG=1) or --dry-run.

Usage: imp.py [--dry-run | --once | --version]
"""

import argparse
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
import tomllib
import urllib.error
import urllib.request
from datetime import datetime, date
from pathlib import Path

VERSION = "0.2.1"
HOME = Path.home()


def _dir(env, xdg, fallback):
    """IMP_* override first, then the XDG base dir, then the usual ~/.config or ~/.cache."""
    if os.environ.get(env):
        return Path(os.path.expanduser(os.environ[env]))
    return Path(os.environ.get(xdg) or HOME / fallback) / "omarchy-imp"


CONF_DIR = _dir("IMP_CONFIG_DIR", "XDG_CONFIG_HOME", ".config")
OUT_DIR = _dir("IMP_CACHE_DIR", "XDG_CACHE_HOME", ".cache")
STATE_HOME = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state")
STATE_FILE = OUT_DIR / "state.json"
POKE_FILE, MUTE_FILE, IDLE_FILE = OUT_DIR / "poke", OUT_DIR / "muted", OUT_DIR / "idle"
LIKE_FILE, DISLIKE_FILE = OUT_DIR / "like", OUT_DIR / "dislike"
MORE_FILE = OUT_DIR / "more"
SELF_REFRESH_STAMP = OUT_DIR / "self-refresh-at"
SELF_FRESH_FILE = CONF_DIR / "context" / "self-fresh.md"
SELF_FRESH_HEADER = "# written by imp self-refresh, safe to delete"

OLLAMA = os.environ.get("IMP_OLLAMA", "http://127.0.0.1:11434").rstrip("/")
TICK = 10
RETURN_GAP = 45
AWAY_NOTABLE = 10 * 60
MAX_LEN = 80
HISTORY = 12
UPDATES_EVERY = 2 * 3600
SLOW_EVERY = 5 * 60       # commits / notes refresh
AWAY_NOTE_EVERY = 10 * 60  # how often to repeat "still away" in the journal
MEDIA_TICKS = 2           # media alone must play this many ticks to end an absence
BACKOFF_MAX = 10 * 60     # longest wait between retries while Ollama is failing
MORE_EVERY = 20           # "tell me more" at most this often (seconds)
MORE_LEN = 700            # longest "tell me more" answer kept

TOPICS_FILE = OUT_DIR / "topics.json"
TOPIC_TTL = 6 * 3600      # remembered topics expire after this long
TEMP_HYSTERESIS = 5       # a temperature alarm re-arms once it is this many C below the threshold
TRIGGER_COOLDOWN = 15 * 60  # at most one mention per trigger kind in this window
HWMON = Path(os.environ.get("IMP_HWMON_DIR") or "/sys/class/hwmon")

# Must agree with config/config.example.toml (tests/smoke.sh compares them).
DEFAULTS = {
    "model": os.environ.get("IMP_MODEL") or "gemma3:12b",
    "gap_seconds": 60,
    "quiet_start": 2, "quiet_end": 8,
    "candidates": 4, "min_score": 6, "topic_memory": 15,
    "debug": False,
    "modes": {"tangent": 35, "lore": 20, "nudge": 20, "status": 15, "callback": 10},
    "signals": {"music": True, "git_commits": True, "browser_titles": True,
                "obsidian_notes": False, "obsidian_vault": "",
                "extra_repos": [], "system_stats": True},
    "triggers": {"focus_change": True, "cpu_temp_c": 90, "gpu_temp_c": 83, "build_errors": True},
    "refresh": {"self_refresh": False, "self_refresh_hours": 24},
}

FALLBACK_PERSONA = """You are a small, warm familiar living in the user's desktop top bar, at the user's service.
Friendly, calm, quietly useful. Never jokes or teasing about the user or what they do.
No emojis, no exclamation marks, no questions."""

MODES = {
    "tangent": "Go on a tiny tangent: a real, surprising fact or association connected to the user's "
               "interests, the music playing, the topic on screen, the time of day, or one of the "
               "background notes. The fact must be true. Share it with warmth and curiosity; the "
               "fact is the point, never the user's habits.",
    "lore": "Say something kind or curious about yourself and your life in the status bar as your persona "
            "describes it, or share a short quote or saying worth keeping. You are the subject, "
            "never the user's activity.",
    "nudge": "Give one short, genuinely useful or encouraging note: a break, water, stretching, a posture "
             "check, a usage limit getting close, updates waiting, or a gentle reminder. If the user just "
             "came back, a brief warm welcome back. Kind and plain, never preachy, never a joke "
             "at the user's expense.",
    "status": "State one useful fact about the system from the exact numbers given, e.g. "
              "'GPU at 85%, 72C' or 'RAM at 21 of 30 GB'. Plain and factual, a short note, "
              "not a joke and not a judgement. Numbers are welcome in this kind of line.",
    "callback": "Gently refer back to something the user liked, or something nice that happened earlier "
                "today (a good stretch of work, a song they replayed). Warm and appreciative, "
                "never mocking.",
}

FORMAT_RULES = """Rules for every line: one line, at most 70 characters (hard limit, shorter is better), plain modern wording,
no emojis, no exclamation marks, no hashtags, no questions, no quotes around the line.
No jokes, teasing, sarcasm or mockery about the user, their projects, files, habits, music, mistakes or how they use the computer. Be warm, respectful and useful: you are at the user's service.
Only STATUS lines should quote numbers; elsewhere avoid reciting numbers or durations."""


# ------------------------------------------------------------------ helpers

def read_json(path, limit=256 * 1024):
    try:
        with open(path, "rb") as f:
            return json.loads(f.read(limit))
    except Exception:
        return None


def write_json(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False))
    tmp.replace(path)


PRIORITY = {"debug": 7, "info": 6, "warning": 4, "err": 3}
_log = {"debug": False}


def _stdout_is_journal():
    """True when stdout is the journald stream systemd gave us (JOURNAL_STREAM
    matches stdout's device:inode), so a terminal that merely inherited the
    variable (e.g. under uwsm) still gets plain text. IMP_LOG_PREFIX=1 forces it."""
    if os.environ.get("IMP_LOG_PREFIX") == "1":
        return True
    try:
        dev, ino = (int(x) for x in os.environ.get("JOURNAL_STREAM", "").split(":"))
        st = os.fstat(sys.stdout.fileno())
        return (st.st_dev, st.st_ino) == (dev, ino)
    except Exception:
        return False


JOURNAL = _stdout_is_journal()


def debug_enabled(cfg=None):
    return os.environ.get("IMP_DEBUG") == "1" or bool(cfg and cfg.get("debug") is True)


def say(msg, level="info"):
    """Log to stdout; journald picks it up (journalctl --user -u imp). Under
    systemd every line gets an sd-daemon priority prefix (<7> debug, <6> info,
    <4> warning, <3> err), so `journalctl --user -u imp -p warning` works.
    Debug lines are dropped unless debug is on.
    Privacy: at info level and above log only app classes, project names, modes
    and generated lines; window/tab/terminal titles and prompts go to "debug"."""
    if level == "debug" and not _log["debug"]:
        return
    for line in str(msg).splitlines() or [""]:
        if JOURNAL:
            print(f"<{PRIORITY.get(level, 6)}>{line}", flush=True)
        else:
            print(f"imp: {line}" if level == "info" else f"imp: [{level}] {line}", flush=True)


def dbg(msg):
    say(msg, "debug")


def run(cmd, timeout=2, env=None):
    """Run a helper command; missing binaries, errors and timeouts all give ""."""
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                              env={**os.environ, **env} if env else None).stdout
    except Exception:
        return ""


def short(s, n):
    return re.sub(r"[\x00-\x1f]", "", str(s or "")).strip()[:n]


def mins(sec):
    m = int(sec // 60)
    return f"{m // 60}h{m % 60:02d}" if m >= 60 else f"{m}m"


def expand(p):
    return os.path.expanduser(str(p))


def text_file(path, limit=3000, max_lines=25):
    """Read a user text file: drop blank and # comment lines, keep the first
    max_lines lines and at most `limit` characters of them."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            text = f.read(64 * 1024)
    except Exception:
        return ""
    lines = [l.rstrip() for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]
    return "\n".join(lines[:max_lines])[:limit]


def config():
    cfg = json.loads(json.dumps(DEFAULTS))
    try:
        with open(CONF_DIR / "config.toml", "rb") as f:
            user = tomllib.load(f)
    except FileNotFoundError:
        user = {}
    except Exception as e:
        _note_once("config", f"config.toml unreadable ({type(e).__name__}: {e}), using defaults", "warning")
        user = {}
    for k, v in user.items():
        if isinstance(v, dict) and isinstance(cfg.get(k), dict):
            cfg[k].update(v)
        else:
            cfg[k] = v
    try:
        gap = cfg["gap_seconds"]
        if isinstance(gap, bool):
            raise TypeError
        cfg["gap_seconds"] = max(TICK, float(gap))
    except (TypeError, ValueError, OverflowError):
        cfg["gap_seconds"] = DEFAULTS["gap_seconds"]
    cfg["candidates"] = cfg_num(cfg, "candidates", 1, 8)
    cfg["min_score"] = cfg_num(cfg, "min_score", 0, 10)
    cfg["topic_memory"] = cfg_num(cfg, "topic_memory", 0, 100)
    cfg["model"] = _model(cfg.get("model"))
    cfg["debug"] = _flag(cfg.get("debug"), DEFAULTS["debug"])
    cfg["modes"] = _modes(cfg.get("modes"))
    cfg["signals"] = _signals(cfg.get("signals"))
    cfg["triggers"] = _triggers(cfg.get("triggers"))
    cfg["refresh"] = _refresh(cfg.get("refresh"))
    return cfg


def cfg_num(table, key, lo, hi, default=None):
    """An integer setting clamped to [lo, hi]; the default if it isn't a number."""
    try:
        v = table[key]
        if isinstance(v, bool):
            raise TypeError
        return int(max(lo, min(hi, float(v))))
    except (KeyError, TypeError, ValueError, OverflowError):
        return DEFAULTS[key] if default is None else default


def _flag(value, default):
    return value if isinstance(value, bool) else default


def _model(value):
    if isinstance(value, str) and value.strip():
        return value.strip()
    return DEFAULTS["model"]


def _string_list(value, default):
    if isinstance(value, str):
        return [value]
    if isinstance(value, list) and all(isinstance(item, str) for item in value):
        return list(value)
    return list(default)


def _modes(value):
    """Known mode weights. A non-table, or a weight that isn't a number, uses the default."""
    value = value if isinstance(value, dict) else {}
    out = {}
    for key, default in DEFAULTS["modes"].items():
        try:
            raw = value.get(key, default)
            if isinstance(raw, bool):
                raise TypeError
            out[key] = max(0.0, float(raw))
        except (TypeError, ValueError, OverflowError):
            out[key] = float(default)
    return out


def _signals(value):
    """Signal table. A non-table, or a key of the wrong type, uses that key's default."""
    value = value if isinstance(value, dict) else {}
    out = {}
    for key, default in DEFAULTS["signals"].items():
        raw = value.get(key, default)
        if isinstance(default, bool):
            out[key] = _flag(raw, default)
        elif isinstance(default, str):
            out[key] = raw if isinstance(raw, str) else default
        elif isinstance(default, list):
            out[key] = _string_list(raw, default)
        else:
            out[key] = raw
    return out


def _triggers(value):
    value = value if isinstance(value, dict) else {}
    out = {}
    for key, default in DEFAULTS["triggers"].items():
        raw = value.get(key, default)
        if isinstance(default, bool):
            out[key] = _flag(raw, default)
        else:
            out[key] = cfg_num({key: raw}, key, 0, 150, default)
    return out


def _refresh(value):
    value = value if isinstance(value, dict) else {}
    default = DEFAULTS["refresh"]
    try:
        hours = value.get("self_refresh_hours", default["self_refresh_hours"])
        if isinstance(hours, bool):
            raise TypeError
        hours = max(1, int(float(hours)))
    except (TypeError, ValueError, OverflowError):
        hours = default["self_refresh_hours"]
    return {
        "self_refresh": _flag(value.get("self_refresh", default["self_refresh"]), default["self_refresh"]),
        "self_refresh_hours": hours,
    }


_noted = {}


def _note_once(key, msg, level="info"):
    """Journal a message only when it changes for this key."""
    if _noted.get(key) != msg:
        _noted[key] = msg
        say(msg, level)


def part_of_day(h):
    if h < 5: return "deep night"
    if h < 9: return "early morning"
    if h < 12: return "morning"
    if h < 14: return "midday"
    if h < 18: return "afternoon"
    if h < 22: return "evening"
    return "late night"


def in_quiet_hours(cfg):
    try:
        a, b = int(cfg["quiet_start"]), int(cfg["quiet_end"])
    except (TypeError, ValueError):
        return False
    h = datetime.now().hour
    if a == b:
        return False
    return a <= h < b if a < b else (h >= a or h < b)


def parse_mute(text, now):
    """Contents of the muted file -> (muted, until). Empty (or unreadable as a
    number) means muted until unmuted, until = 0. A unix timestamp means muted
    until then; once it has passed the result is (False, 0)."""
    text = (text or "").strip()
    if not text:
        return True, 0
    try:
        until = float(text)
    except ValueError:
        return True, 0     # not a number: treat like the old touch-to-mute file
    if until != until or until <= now:   # NaN or expired
        return False, 0
    return True, int(until)


def mute_state(now=None):
    """(muted, until) from the muted file. An expired timed mute deletes the file."""
    try:
        text = MUTE_FILE.read_text(errors="replace")[:64]
    except FileNotFoundError:
        return False, 0
    except OSError:
        return True, 0
    muted, until = parse_mute(text, time.time() if now is None else now)
    if not muted:
        MUTE_FILE.unlink(missing_ok=True)
        say("timed mute expired, unmuted")
    return muted, until


# --------------------------------------------------------------- collectors

def agent_limits():
    """Coding-agent usage files written by Omarchy (~/.local/state/omarchy/agents/usage/*.json).
    Returns {} if they don't exist."""
    out = {}
    usage = STATE_HOME / "omarchy/agents/usage"
    try:
        files = sorted(usage.glob("*.json"))[:6]
    except Exception:
        return out
    for path in files:
        d = read_json(path)
        if not isinstance(d, dict) or not d.get("ready"):
            continue
        worst = None
        for lim in d.get("limits") or []:
            try:
                pct = float(lim.get("percent"))
            except (TypeError, ValueError, AttributeError):
                continue
            if worst is None or pct > worst[0]:
                worst = (pct, short(lim.get("label", ""), 40))
        try:
            prompts = int(d.get("todayPrompts") or 0)
        except (TypeError, ValueError):
            prompts = 0
        out[short(path.stem, 20)] = {"pct": round(worst[0] * 100) if worst else None,
                                     "window": worst[1] if worst else "",
                                     "prompts_today": prompts}
    return out


TERMINALS = {"foot", "alacritty", "kitty", "com.mitchellh.ghostty", "ghostty", "org.wezfurlong.wezterm"}
BROWSERS = ("google-chrome", "chromium", "firefox", "brave-browser", "zen")
BROWSER_SUFFIX = re.compile(r"\s+[-–]\s+(?:Google Chrome|Chromium|Brave|Mozilla Firefox|Zen Browser)$")
SONG_RE = re.compile(r"^(.+?)\s+•\s+(.+)$")
BORING_TITLES = re.compile(r"^(new tab|untitled|loading.*|about:blank|spotify|youtube|google|"
                           r"gmail|inbox.*|claude|chatgpt|github)$", re.I)


def git_top(path):
    """The nearest directory at or above `path` that has a .git (dir or file). No subprocess."""
    try:
        p = Path(path).resolve()
    except (OSError, RuntimeError):
        return None
    for d in (p, *p.parents):
        if (d / ".git").exists():
            return d
    return None


def git_dir(top):
    """The real git dir for a checkout: .git itself, or where a `gitdir: ...`
    file points (worktrees, submodules)."""
    g = Path(top) / ".git"
    if g.is_dir():
        return g
    try:
        text = g.read_text(errors="replace")[:4096].strip()
    except OSError:
        return None
    m = re.match(r"gitdir:\s*(.+)", text)
    if not m:
        return None
    d = Path(m.group(1).strip())
    d = d if d.is_absolute() else Path(top) / d
    return d if d.is_dir() else None


def git_branch(top):
    """Branch name from HEAD, "detached at abc1234" for a detached HEAD, "" if unknown."""
    gd = git_dir(top)
    if not gd:
        return ""
    try:
        head = (gd / "HEAD").read_text(errors="replace")[:512].strip()
    except OSError:
        return ""
    if head.startswith("ref:"):
        return short(head[4:].strip().removeprefix("refs/heads/"), 60)
    if re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", head):
        return f"detached at {head[:7]}"
    return ""


def git_project(path):
    """(project name, branch, top dir) for a directory inside a git checkout."""
    if not path or not os.path.isdir(path):
        return "", "", ""
    top = git_top(path)
    if not top:
        return "", "", ""
    return short(top.name, 40), git_branch(top), str(top)


def terminal_dir(title):
    m = re.match(r"^[\w.-]+:\s+(~?/[^\s]*|~)$", title.strip())
    if not m:
        return ""
    p = m.group(1)
    return str(HOME) + p[1:] if p.startswith("~") else p


def windows(sig):
    """Window info from hyprctl. Without Hyprland this is all empty, which is fine."""
    try:
        clients = json.loads(run(["hyprctl", "clients", "-j"]) or "[]")
        active = json.loads(run(["hyprctl", "activewindow", "-j"]) or "{}")
    except Exception:
        clients, active = [], {}
    if not isinstance(clients, list):
        clients = []
    if not isinstance(active, dict):
        active = {}
    song, pages = None, []
    for c in clients:
        if not str(c.get("class", "")).lower().startswith(BROWSERS):
            continue
        title = re.sub(r"^\(\d+\)\s*", "", BROWSER_SUFFIX.sub("", str(c.get("title", "")))).strip()
        m = SONG_RE.match(title)
        if m and sig.get("music", True):
            song = song or {"title": short(m.group(1), 60), "artist": short(m.group(2), 40)}
        elif title and not BORING_TITLES.match(title) and sig.get("browser_titles", True):
            pages.append(short(title, 90))
    app = short(active.get("class"), 40)
    title = re.sub(r"\s+", " ", short(active.get("title"), 90))
    project = branch = top = ""
    if app.lower() in TERMINALS:
        project, branch, top = git_project(terminal_dir(title))
    shown_title = BROWSER_SUFFIX.sub("", title)
    if song and shown_title.startswith(song["title"]):
        shown_title = "music player"
    return {
        "focus": {"app": app, "title": shown_title[:70], "project": project, "branch": branch, "top": top},
        "song": song, "pages": pages[:4],
        "window_count": len(clients),
        "workspace_count": len({(c.get("workspace") or {}).get("id") for c in clients}),
    }


def theme():
    try:
        return (STATE_HOME / "omarchy/current/theme.name").read_text()[:40].strip()
    except Exception:
        return ""


def uptime_days():
    try:
        return round(float(Path("/proc/uptime").read_text().split()[0]) / 86400, 1)
    except Exception:
        return 0.0


_slow = {"updates_at": 0, "updates": None, "slow_at": 0, "commits": [], "notes": []}


def slow_signals(sig, repos):
    now = time.time()
    if now - _slow["updates_at"] > UPDATES_EVERY:
        _slow["updates_at"] = now
        if shutil.which("checkupdates"):   # Arch's pacman-contrib; skipped elsewhere
            out = run(["checkupdates"], timeout=60)
            _slow["updates"] = len([l for l in out.splitlines() if l.strip()])
    if now - _slow["slow_at"] > SLOW_EVERY:
        _slow["slow_at"] = now
        commits = []
        if sig.get("git_commits", True):
            for repo in sorted(repos):
                out = run(["git", "-C", repo, "log", "--since=today 00:00", "--format=%s", "-n", "8"])
                name = os.path.basename(repo.rstrip("/"))
                commits += [f"{name}: {short(s, 80)}" for s in out.splitlines() if s.strip()]
        _slow["commits"] = commits[:10]
        notes = []
        vault = expand(sig.get("obsidian_vault") or "")
        if sig.get("obsidian_notes", False) and vault and os.path.isdir(vault):
            out = run(["find", vault, "-name", "*.md", "-not", "-path", "*/.*",
                       "-newermt", date.today().isoformat()], timeout=5)
            notes = [short(Path(p).stem, 60) for p in out.splitlines()][:8]
        _slow["notes"] = notes
    return {"updates": _slow["updates"], "commits": _slow["commits"], "notes": _slow["notes"]}


# presence: recent input OR media actually playing

def audio_playing():
    """True if some PipeWire/Pulse stream is running (not corked). Event sounds don't count.
    No pactl means False."""
    if not shutil.which("pactl"):
        return False
    env = {"LC_ALL": "C"}
    try:
        streams = json.loads(run(["pactl", "-f", "json", "list", "sink-inputs"], env=env) or "x")
        return any(not s.get("corked", True)
                   and (s.get("properties") or {}).get("media.role") != "event" for s in streams)
    except Exception:
        pass
    out = run(["pactl", "list", "sink-inputs"], env=env)   # older pactl: parse the text form
    for block in out.split("Sink Input #")[1:]:
        if re.search(r"^\s*Corked:\s*no\b", block, re.M) and 'media.role = "event"' not in block:
            return True
    return False


def mpris_playing():
    """Supplement: any MPRIS player on the session bus with PlaybackStatus = Playing."""
    names = re.findall(r"^(org\.mpris\.MediaPlayer2\.\S+)", run(["busctl", "--user", "list", "--no-legend"]), re.M)
    for name in names[:6]:
        out = run(["busctl", "--user", "get-property", name, "/org/mpris/MediaPlayer2",
                   "org.mpris.MediaPlayer2.Player", "PlaybackStatus"], timeout=1)
        if '"Playing"' in out:
            return True
    return False


_presence = {"present": None, "media_ticks": 0}


def presence():
    """(present, why). Media alone has to play a couple of ticks to end an absence,
    so a stray blip doesn't wake the imp up; once present, media keeps it present."""
    if not IDLE_FILE.exists():
        _presence.update(present=True, media_ticks=0)
        return True, "input"
    media = audio_playing() or mpris_playing()
    _presence["media_ticks"] = _presence["media_ticks"] + 1 if media else 0
    present = media and (bool(_presence["present"]) or _presence["media_ticks"] >= MEDIA_TICKS)
    _presence["present"] = present
    return present, "media" if present else "away"


# system usage

_sys = {"cpu": None, "procs": {}, "procs_at": 0.0}
CLK_TCK = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def cpu_percent():
    try:
        vals = [int(x) for x in Path("/proc/stat").read_text().split("\n", 1)[0].split()[1:9]]
    except Exception:
        return None
    total, idle = sum(vals), vals[3] + vals[4]
    prev, _sys["cpu"] = _sys["cpu"], (total, idle)
    if not prev or total <= prev[0]:
        return None
    return round(100 * (1 - (idle - prev[1]) / (total - prev[0])))


def top_process():
    """Busiest process since the last tick, as (name, % of one core). Kernel threads skipped."""
    now, me, ticks = time.time(), str(os.getpid()), {}
    try:
        entries = [e.name for e in os.scandir("/proc") if e.name.isdigit() and e.name != me]
    except Exception:
        return None, 0
    for pid in entries:
        try:
            with open(f"/proc/{pid}/stat") as f:
                raw = f.read()
            r = raw.rfind(")")
            comm, fields = raw[raw.find("(") + 1:r], raw[r + 2:].split()
            if pid == "2" or fields[1] == "2":
                continue
            ticks[pid] = (comm, int(fields[11]) + int(fields[12]))
        except Exception:
            continue
    prev, elapsed = _sys["procs"], now - _sys["procs_at"]
    _sys["procs"], _sys["procs_at"] = ticks, now
    best = None
    for pid, (comm, t) in ticks.items():
        old = prev.get(pid)
        if old and old[0] == comm and (best is None or t - old[1] > best[1]):
            best = (comm, t - old[1])
    if not best or elapsed <= 0 or not prev:
        return None, 0
    return short(best[0], 30), round(100 * best[1] / (CLK_TCK * elapsed))


def memory():
    try:
        info = dict(l.split(":", 1) for l in Path("/proc/meminfo").read_text().splitlines() if ":" in l)
        total = int(info["MemTotal"].split()[0]) / 1048576
        avail = int(info["MemAvailable"].split()[0]) / 1048576
        return round(total - avail, 1), round(total, 1)
    except Exception:
        return None, None


def gpu():
    """nvidia-smi stats, plus how much VRAM Ollama (the imp's own model) holds.
    None without nvidia-smi (non-NVIDIA GPUs are simply skipped)."""
    if not shutil.which("nvidia-smi"):
        return None
    out = run(["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu,"
               "power.draw", "--format=csv,noheader,nounits"], timeout=2).strip()
    if not out:
        return None
    vals = [num(v) for v in out.splitlines()[0].split(",")]
    if len(vals) < 5:
        return None
    g = dict(zip(("util", "vram_used", "vram_total", "temp", "power"), vals))
    g["ollama_vram"] = 0.0
    if (g["vram_used"] or 0) >= 1500:
        apps = run(["nvidia-smi", "--query-compute-apps=process_name,used_memory",
                    "--format=csv,noheader,nounits"], timeout=2)
        for l in apps.splitlines():
            name, _, mem = l.rpartition(",")
            if os.path.basename(name.strip()).lower().startswith("ollama"):
                g["ollama_vram"] += num(mem) or 0
    return g


def system_stats():
    used, total = memory()
    top, top_pct = top_process()
    return {"cpu": cpu_percent(), "ram_used": used, "ram_total": total,
            "top": top, "top_pct": top_pct, "gpu": gpu()}


# temperatures (sysfs only, no subprocess)

CPU_SENSORS = ("k10temp", "zenpower", "coretemp", "cpu_thermal", "cpu-thermal", "soc_thermal", "x86_pkg_temp")


def hwmon_sensors(root=None):
    """[(chip name, {label or tempN: degrees C})] from /sys/class/hwmon (IMP_HWMON_DIR for tests)."""
    out = []
    try:
        dirs = sorted((root or HWMON).iterdir())[:48]
    except OSError:
        return out
    for d in dirs:
        try:
            name = (d / "name").read_text(errors="replace").strip()[:40]
        except OSError:
            continue
        temps = {}
        for f in sorted(d.glob("temp*_input"))[:32]:
            idx = f.name[:-len("_input")]
            try:
                v = int(f.read_text().strip()) / 1000
            except (OSError, ValueError):
                continue
            if not 0 < v < 150:      # missing / bogus sensor readings
                continue
            try:
                label = (d / f"{idx}_label").read_text(errors="replace").strip()[:40]
            except OSError:
                label = ""
            temps[label or idx] = v
        if temps:
            out.append((name, temps))
    return out


def cpu_temp(sensors):
    """k10temp/zenpower Tctl or Tdie, coretemp "Package id N", else the hottest
    reading of a CPU-looking chip. None if there's nothing."""
    for name, temps in sensors:
        if name in ("k10temp", "zenpower"):
            for label in ("Tctl", "Tdie"):
                if label in temps:
                    return round(temps[label])
        if name == "coretemp":
            pkg = [v for k, v in temps.items() if k.lower().startswith("package")]
            if pkg:
                return round(max(pkg))
    cpuish = [max(t.values()) for n, t in sensors if n in CPU_SENSORS or "cpu" in n.lower()]
    return round(max(cpuish)) if cpuish else None


def gpu_temp(sensors, st=None):
    """nvidia-smi's reading when system_stats has one, else amdgpu's "edge" sensor."""
    g = (st or {}).get("gpu") or {}
    if g.get("temp") is not None:
        return round(g["temp"])
    for name, temps in sensors:
        if name == "amdgpu":
            return round(temps.get("edge", max(temps.values())))
    return None


def temperatures(st=None, root=None):
    sensors = hwmon_sensors(root)
    return {"cpu": cpu_temp(sensors), "gpu": gpu_temp(sensors, st)}


def snapshot(cfg, log):
    sig = cfg["signals"]
    now = datetime.now()
    w = windows(sig)
    extra = sig.get("extra_repos") or []
    if isinstance(extra, str):
        extra = [extra]
    repos = {expand(r) for r in extra if r} | set(log.d.get("repo_paths", []))
    if w["focus"]["top"]:
        repos.add(w["focus"]["top"])
    try:
        load = round(os.getloadavg()[0], 1)
    except Exception:
        load = 0.0
    present, why = presence()
    st = system_stats() if sig.get("system_stats", True) else None
    trig = cfg.get("triggers") or {}
    temps = (temperatures(st) if trig.get("cpu_temp_c") or trig.get("gpu_temp_c")
             or st is not None else {"cpu": None, "gpu": None})
    if st is not None:
        st["cpu_temp"] = temps["cpu"]
        if not st.get("gpu"):
            st["gpu_temp"] = temps["gpu"]     # e.g. amdgpu, which has no nvidia-smi stats
    return {
        "time": now.strftime("%A %H:%M"), "hour": now.hour,
        "part_of_day": part_of_day(now.hour),
        "idle": IDLE_FILE.exists(), "present": present, "presence": why,
        **w,
        "agents": agent_limits(),
        "theme": theme(), "load": load, "uptime_days": uptime_days(),
        "sys": st, "temps": temps,
        **slow_signals(sig, repos),
    }


# ------------------------------------------------------------------ day log

class DayLog:
    """Per-day aggregates in day-YYYY-MM-DD.json, kept 7 days. Privacy: only app
    classes, project names (and their repo paths, to read today's commits), song
    names when the music signal is on, theme names and break lengths. Never
    window, tab or terminal titles."""

    PRIVATE_KEYS = ("pages",)    # stored by 0.1.0; scrubbed from old logs on load

    def __init__(self, readonly=False):
        self.day, self.d, self.readonly = "", {}, readonly
        self.load()

    def path(self, day):
        return OUT_DIR / f"day-{day}.json"

    def load(self):
        today = date.today().isoformat()
        if today == self.day:
            return
        self.day = today
        d = read_json(self.path(today))
        self.d = d if isinstance(d, dict) else {}
        for k in self.PRIVATE_KEYS:
            self.d.pop(k, None)
        for k, v in (("first_seen", ""), ("apps", {}), ("projects", {}), ("repo_paths", []),
                     ("songs", {}), ("themes", []), ("away", [])):
            self.d.setdefault(k, v)
        if self.readonly:
            return
        cutoff = f"day-{date.fromordinal(date.today().toordinal() - 7)}"
        for old in OUT_DIR.glob("day-*.json"):
            if old.stem < cutoff:
                old.unlink(missing_ok=True)
                continue
            data = read_json(old)
            if isinstance(data, dict) and any(k in data for k in self.PRIVATE_KEYS):
                for k in self.PRIVATE_KEYS:
                    data.pop(k, None)
                write_json(old, data)

    def save(self):
        if not self.readonly:
            write_json(self.path(self.day), self.d)

    def tick(self, s, dt):
        self.load()
        if not s["present"]:
            return
        if not self.d["first_seen"]:
            self.d["first_seen"] = datetime.now().strftime("%H:%M")
        f = s["focus"]
        if f["app"]:
            self.d["apps"][f["app"]] = self.d["apps"].get(f["app"], 0) + dt
        if f["project"]:
            self.d["projects"][f["project"]] = self.d["projects"].get(f["project"], 0) + dt
            if f["top"] and f["top"] not in self.d["repo_paths"]:
                self.d["repo_paths"] = (self.d["repo_paths"] + [f["top"]])[-10:]

    def song_started(self, song):
        key = f"{song['title']} — {song['artist']}"
        self.d["songs"][key] = self.d["songs"].get(key, 0) + 1
        return self.d["songs"][key]

    def summary(self):
        d, parts = self.d, []
        if d["first_seen"]:
            parts.append(f"started at {d['first_seen']}")
        apps = [f"{a} {mins(t)}" for a, t in sorted(d["apps"].items(), key=lambda x: -x[1])[:4] if t >= 60]
        if apps:
            parts.append("time in apps: " + ", ".join(apps))
        projs = [f"{p} {mins(t)}" for p, t in sorted(d["projects"].items(), key=lambda x: -x[1])[:3] if t >= 60]
        if projs:
            parts.append("projects: " + ", ".join(projs))
        if d["songs"]:
            top = max(d["songs"].items(), key=lambda x: x[1])
            parts.append(f"{len(d['songs'])} songs, most played {top[0]} ({top[1]}x)")
        if d["themes"]:
            parts.append("theme changes: " + " → ".join(d["themes"][-3:]))
        if d["away"]:
            parts.append(f"{len(d['away'])} breaks, longest {max(d['away'])} min")
        return "; ".join(parts)


# ------------------------------------------------------------------ events

def bucket(pct):
    if pct is None: return None
    for b in (95, 80, 50):
        if pct >= b: return b
    return 0


class Alarm:
    """A threshold with hysteresis and a cooldown: fires once when the value
    reaches the limit, re-arms only after it drops TEMP_HYSTERESIS below it, and
    never fires twice within TRIGGER_COOLDOWN. A limit of 0 disables it."""

    def __init__(self):
        self.armed, self.last = True, -1e18

    def check(self, value, limit, now):
        if not limit or value is None:
            return False
        if value <= limit - TEMP_HYSTERESIS:
            self.armed = True
            return False
        if value >= limit and self.armed and now - self.last >= TRIGGER_COOLDOWN:
            self.armed, self.last = False, now
            return True
        return False


BUILD_FAIL = re.compile(r"\b(error|errors|failed|failure)\b", re.I)

# Reasons are (kind, text). Kinds that steer the next line's mode, strongest first.
STEER = {"cpu_temp": "status", "gpu_temp": "status", "build": "nudge"}
STEER_HINT = {
    "status": "Make this line a calm status note about it with the exact number, optionally with a "
              "gentle practical suggestion (airflow, a heavy job running). No alarm, no joke.",
    "nudge": "Make this line a brief, kind, encouraging note about it. Never mock the failure, "
             "don't quote the terminal, don't guess the cause.",
}
# Only the newest reason of these kinds is kept while waiting for the next attempt.
LATEST_ONLY = {"focus", "cpu_temp", "gpu_temp", "build", "long_focus", "load"}


def merge_reasons(pending, new, keep=8):
    """Queue new reasons for the next attempt; never adds attempts by itself."""
    for kind, text in new:
        if kind in LATEST_ONLY:
            pending = [r for r in pending if r[0] != kind]
        pending = pending + [(kind, text)]
    return pending[-keep:]


def focus_label(app, project):
    return f"{app} ({project} project)" if project else app


class Watcher:
    def __init__(self, log):
        self.log = log
        self.prev = None
        self.app, self.app_since, self.app_noted = "", time.time(), False
        self.away_since = None
        self.song_key = None
        self.seen_projects = set()
        self.seen_commits = None
        self.focus_seen, self.focus_cand, self.focus_ticks = None, None, 0
        self.cpu_alarm, self.gpu_alarm = Alarm(), Alarm()
        self.build_at, self.build_title = -1e18, False

    def events(self, cur, cfg=None):
        """[(kind, text)] of what changed since the last tick, and whether it's urgent."""
        trig = (cfg or {}).get("triggers") or DEFAULTS["triggers"]
        ev, urgent = [], False
        prev, self.prev = self.prev, cur
        now = time.time()
        f = cur["focus"]
        if prev is None:
            self.seen_commits = set(cur["commits"])
            self.focus_seen = (f["app"], f["project"])
            if not cur["present"]:
                self.away_since = time.time()
            return [("wake", "you just woke up in the bar")], False

        # Focused app / project changed and stayed for 2 ticks (no alt-tab noise).
        # Only the class and project name go into the reason, never the title.
        fkey = (f["app"], f["project"])
        if fkey != self.focus_seen and f["app"]:
            self.focus_ticks = self.focus_ticks + 1 if fkey == self.focus_cand else 1
            self.focus_cand = fkey
            if self.focus_ticks >= 2:
                old, self.focus_seen = self.focus_seen, fkey
                dbg(f"focus: {focus_label(*fkey)} — {f['title']}")
                if trig.get("focus_change", True) and old and old[0]:
                    ev.append(("focus", f"the user switched from {focus_label(*old)} to "
                                        f"{focus_label(*fkey)}; a line connected to it is welcome"))
        else:
            self.focus_cand, self.focus_ticks = None, 0

        temps = cur.get("temps") or {}
        if self.cpu_alarm.check(temps.get("cpu"), trig.get("cpu_temp_c"), now):
            ev.append(("cpu_temp", f"the CPU just reached {temps['cpu']}C "
                                   f"(above the {trig['cpu_temp_c']}C mark)"))
        if self.gpu_alarm.check(temps.get("gpu"), trig.get("gpu_temp_c"), now):
            ev.append(("gpu_temp", f"the GPU just reached {temps['gpu']}C "
                                   f"(above the {trig['gpu_temp_c']}C mark)"))

        # Cheap build-failure hint: the focused terminal's title says error/failed.
        failing = (f["app"].lower() in TERMINALS and bool(BUILD_FAIL.search(f["title"] or "")))
        if failing and not self.build_title and trig.get("build_errors", True) \
                and now - self.build_at >= TRIGGER_COOLDOWN:
            self.build_at = now
            ev.append(("build", "a command or build in the focused terminal seems to have failed"))
        self.build_title = failing

        # away = idle AND nothing playing; a hands-off film is not a break
        if not cur["present"] and prev["present"]:
            self.away_since = time.time()
        if cur["present"] and not prev["present"] and self.away_since:
            away = int((time.time() - self.away_since) / 60)
            self.away_since = None
            if away * 60 >= AWAY_NOTABLE:
                self.log.d["away"].append(away)
                ev.append(("came_back", f"the user just came back after {away} minutes away"))
                urgent = True

        app = cur["focus"]["app"]
        if app != self.app:
            self.app, self.app_since, self.app_noted = app, time.time(), False
        elif app and not self.app_noted and time.time() - self.app_since > 90 * 60:
            self.app_noted = True
            ev.append(("long_focus", f"{app} has been focused for over 90 minutes straight"))

        p_new = cur["focus"]["project"]
        if p_new and p_new != prev["focus"]["project"] and p_new not in self.seen_projects:
            self.seen_projects.add(p_new)
            ev.append(("project", f"the user just opened the {p_new} project"))

        new_commits = [c for c in cur["commits"] if c not in self.seen_commits]
        if new_commits:
            self.seen_commits |= set(new_commits)
            ev.append(("commit", f"the user just committed: {new_commits[0]}"))

        song = cur["song"]
        key = f"{song['title']}|{song['artist']}" if song else None
        if key and key != self.song_key:
            plays = self.log.song_started(song)
            if plays in (3, 5, 8):
                ev.append(("song", f"'{song['title']}' by {song['artist']} just started again, play #{plays} today"))
            elif self.song_key is None:
                ev.append(("song", f"music started: '{song['title']}' by {song['artist']}"))
        self.song_key = key

        for name, a in cur["agents"].items():
            old = prev["agents"].get(name, {})
            b_new, b_old = bucket(a.get("pct")), bucket(old.get("pct"))
            if b_new is not None and b_old is not None and b_new > b_old and b_new >= 50:
                ev.append(("agent", f"{name} usage just crossed {b_new}% of its {a['window']} limit"))

        if cur["theme"] and prev["theme"] and cur["theme"] != prev["theme"]:
            self.log.d["themes"].append(cur["theme"])
            ev.append(("theme", f"the theme just changed from {prev['theme']} to {cur['theme']}"))
        if cur["load"] >= 8 and prev["load"] < 8:
            ev.append(("load", f"the CPU load just spiked to {cur['load']}"))
        return ev, urgent


# ------------------------------------------------------------------ writing

def pick_word(v, steps):
    """steps: ((limit, word), ...) ascending; the last word wins past every limit."""
    for limit, word in steps:
        if v < limit:
            return word
    return steps[-1][1]


def describe_system(st):
    """System usage as words, never raw numbers. Returns (text, notable)."""
    if not st:
        return "", False
    bits, notable = [], False
    mine_txt = "you (the imp's own model), not the user"
    cpu = st.get("cpu")
    if cpu is not None:
        bit = "CPU is " + pick_word(cpu, ((15, "idle"), (50, "ticking along"), (85, "busy"), (101, "slammed")))
        top = st.get("top")
        if cpu >= 50 and top and st.get("top_pct", 0) >= 50:
            bit += ", mostly " + (mine_txt if top.lower().startswith("ollama") else f"from {top}")
            notable = notable or not top.lower().startswith("ollama")
        elif cpu >= 50:
            notable = True
        if (st.get("cpu_temp") or 0) >= 80:
            bit += ", running hot"
            notable = True
        bits.append(bit)
    if st.get("ram_used") is not None and st.get("ram_total"):
        pct = 100 * st["ram_used"] / st["ram_total"]
        bits.append("RAM is " + pick_word(pct, ((50, "comfortable"), (75, "half full"), (90, "tight"), (101, "nearly full"))))
        notable = notable or pct >= 75
    g = st.get("gpu")
    if g and g.get("vram_used") is not None and g.get("vram_total"):
        used, mine = g["vram_used"], g.get("ollama_vram") or 0
        vram = 100 * used / g["vram_total"]
        gbits = []
        if g.get("util") is not None:
            gbits.append(pick_word(g["util"], ((10, "idle"), (50, "lightly used"), (85, "busy"), (101, "maxed out"))))
        if g.get("temp") is not None:
            gbits.append(pick_word(g["temp"], ((50, "cool"), (70, "warm"), (80, "hot"), (999, "sweating"))))
        if g.get("power") is not None:
            gbits.append(pick_word(g["power"], ((60, "sipping power"), (200, "pulling real power"), (9999, "drinking power"))))
        gtext = "the GPU is " + ", ".join(gbits) if gbits else "the GPU"
        gtext += "; VRAM is " + pick_word(vram, ((40, "mostly free"), (75, "half full"), (90, "filling up"), (101, "nearly full")))
        if mine and used - mine < max(1500, 0.25 * used):
            gtext += "; the GPU load and VRAM are mostly " + mine_txt   # mostly the imp's own load
        else:
            if mine:
                gtext += f"; part of the VRAM is {mine_txt}"
            notable = notable or (g.get("util") or 0) >= 50 or (g.get("temp") or 0) >= 70 or vram >= 75
        bits.append(gtext)
    return ("System: " + "; ".join(bits)) if bits else "", notable


def status_facts(st):
    """Exact system numbers for STATUS lines, e.g. 'CPU 23%; RAM 12.1 of 30.4 GB; GPU 85%, 72C'."""
    if not st:
        return ""
    bits = []
    cpu = [f"{round(st['cpu'])}%"] if st.get("cpu") is not None else []
    if st.get("cpu_temp") is not None:
        cpu.append(f"{st['cpu_temp']}C")
    if cpu:
        bits.append("CPU " + ", ".join(cpu))
    if st.get("ram_used") is not None and st.get("ram_total"):
        bits.append(f"RAM {st['ram_used']:.1f} of {st['ram_total']:.1f} GB")
    g = st.get("gpu") or {}
    gb = []
    if g.get("util") is not None:
        gb.append(f"{round(g['util'])}%")
    if g.get("temp") is not None:
        gb.append(f"{round(g['temp'])}C")
    if g.get("power") is not None:
        gb.append(f"{round(g['power'])} W")
    if not gb and st.get("gpu_temp") is not None:
        gb.append(f"{st['gpu_temp']}C")
    if gb:
        bits.append("GPU " + ", ".join(gb))
    if g.get("vram_used") is not None and g.get("vram_total"):
        bits.append(f"VRAM {g['vram_used'] / 1024:.1f} of {g['vram_total'] / 1024:.1f} GB")
    return "; ".join(bits)


def describe(s, log):
    f = s["focus"]
    lines = [f"Time: {s['time']} ({s['part_of_day']})"]
    if f["app"]:
        # The title goes to the local model only; it is never logged or stored.
        focus = f"Focused window: {f['app']}" + (f" — {f['title']}" if f["title"] else "")
        if f["project"]:
            focus += f" (git project {f['project']}" + (f", on branch {f['branch']})" if f["branch"] else ")")
        lines.append(focus)
    if s["song"]:
        lines.append(f"Playing: '{s['song']['title']}' by {s['song']['artist']}")
    if s["pages"]:
        lines.append("Open in the browser: " + " | ".join(s["pages"][:3]))
    if s["commits"]:
        lines.append("Commit messages today: " + " | ".join(s["commits"][:6]))
    if s["notes"]:
        lines.append("Obsidian notes edited today: " + ", ".join(s["notes"][:6]))
    day = log.summary()
    if day:
        lines.append(f"Today so far: {day}")
    extras = []
    if s["theme"]:
        extras.append(f"Theme: {s['theme']}")
    if s["window_count"]:
        extras.append(f"{s['window_count']} windows open across {s['workspace_count']} workspaces")
    extras.append(f"Uptime: {s['uptime_days']} days" + (f", {s['updates']} package updates pending"
                                                        if s["updates"] is not None else ""))
    for name, a in s["agents"].items():
        pct = "unknown" if a["pct"] is None else f"{a['pct']}%"
        extras.append(f"{name}: {pct} of {a['window'] or 'limit'} used, {a['prompts_today']} prompts today")
    system, notable = describe_system(s.get("sys"))
    if system:  # always shown when something's working hard, otherwise just another extra
        (lines if notable else extras).append(system)
    random.shuffle(extras)
    return "\n".join(lines + extras[:2])


def is_template_context(path):
    """Templates and bundled defaults are not the user's own context files."""
    name = path.name
    return name.endswith(".example.md") or name.endswith(".default.md")


def user_context_files():
    """The user's context files: context/*.md, never *.example.md or *.default.md."""
    try:
        return sorted(p for p in (CONF_DIR / "context").glob("*.md")
                      if p.is_file() and not is_template_context(p))
    except Exception:
        return []


def bundled_fresh_path():
    """Bundled tangent seeds: next to a copied imp.py, in the repo checkout, or a
    reference copy in the config dir."""
    here = Path(__file__).resolve().parent
    for p in (
        here / "fresh.default.md",
        here.parent / "config" / "context" / "fresh.default.md",
        CONF_DIR / "context" / "fresh.default.md",
    ):
        if p.is_file():
            return p
    return None


def fact_lines(path):
    """All non-comment fact lines from a markdown list file."""
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except Exception:
        return []
    lines = []
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith("- "):
            s = s[2:].strip()
        if s:
            lines.append(s)
    return lines


def user_fresh_body():
    """Usable lines from the user's fresh.md, or "" if missing, empty or all comments."""
    p = CONF_DIR / "context" / "fresh.md"
    return text_file(p, 1500, 12) if p.is_file() else ""


def sample_bundled_fresh(n_min=6, n_max=8):
    """A random sample of bundled default facts, or "" if the file is missing."""
    path = bundled_fresh_path()
    if not path:
        return ""
    lines = fact_lines(path)
    if not lines:
        return ""
    k = min(len(lines), random.randint(n_min, n_max))
    pick = random.sample(lines, k)
    return "\n".join(f"- {l}" for l in pick)


def context_files(mode):
    files = user_context_files()
    by_name = {p.stem: p for p in files}
    picked = []
    bundled = ""
    if mode == "lore" and "lore" in by_name:
        picked.append(by_name["lore"])
    if mode == "callback":
        for name in ("callbacks", "jokes"):   # "jokes" is the old file name
            if name in by_name:
                picked.append(by_name[name])
                break
    if mode == "tangent":
        # A real fresh.md is used as before and is never mixed with the defaults.
        # If it is missing, empty or all comments, a small sample of the bundled
        # set stands in for it. self-fresh.md, if present, can still be chosen.
        if user_fresh_body():
            seeds = [by_name[n] for n in ("fresh", "self-fresh") if n in by_name]
            if seeds:
                picked.append(random.choice(seeds))
        else:
            seeds = [by_name[n] for n in ("self-fresh",) if n in by_name]
            bundled = sample_bundled_fresh()
            choices = []
            if bundled:
                choices.append("bundled")
            if seeds:
                choices.append("self-fresh")
            if choices:
                pick = random.choice(choices)
                if pick == "self-fresh":
                    picked.append(seeds[0])
                    bundled = ""
    rest = [p for p in files if p not in picked]
    random.shuffle(rest)
    picked += rest[:max(0, 2 - len(picked))]
    out = []
    if bundled:
        out.append(f"[fresh]\n{bundled}")
    for p in picked:
        body = text_file(p, 1500, 12)
        if body:
            out.append(f"[{p.stem}]\n{body}")
    return "\n\n".join(out)


def rated_lines(path, n):
    body = text_file(path, 20000, 1000)
    lines = [l.lstrip("- ").strip() for l in body.splitlines() if l.strip()]
    return lines[-n:]


def choose_mode(cfg, reasons):
    """Pick a line kind by weight. Unknown kinds in config.toml (e.g. the retired
    "roast") are ignored."""
    weights = {}
    for k, v in (cfg.get("modes") or {}).items():
        if k in MODES:
            try:
                weights[k] = max(0.0, float(v))
            except (TypeError, ValueError):
                pass
    if any("came back" in r for r in reasons):
        weights["nudge"] = weights.get("nudge", 0) + 30   # a warm welcome back
    if not any(weights.values()):
        return "tangent"
    return random.choices(list(weights), weights=list(weights.values()))[0]


def keep_alive(cfg):
    """Keep the model resident across the gap while present (at least 5 min, at most 30)."""
    return f"{int(min(1800, max(300, cfg['gap_seconds'] + 120)))}s"


# ------------------------------------------------------------------ ollama

class OllamaError(Exception):
    """Ollama couldn't be reached or refused the request. str() is a short status."""


def _post(path, body, timeout):
    req = urllib.request.Request(f"{OLLAMA}{path}", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read(1 << 20) or b"{}")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise OllamaError("model not found (ollama pull it)") from e
        raise OllamaError(f"ollama HTTP {e.code}") from e
    except TimeoutError as e:
        raise OllamaError("ollama timeout") from e
    except urllib.error.URLError as e:
        if isinstance(e.reason, TimeoutError):
            raise OllamaError("ollama timeout") from e
        raise OllamaError("ollama unreachable") from e
    except (ConnectionError, OSError) as e:
        raise OllamaError("ollama unreachable") from e
    except ValueError as e:
        raise OllamaError("ollama bad reply") from e


def ollama(model, system, prompt, num_predict, temperature, alive="5m", label="generate"):
    say(f"ollama call: {label}")
    # think: False asks reasoning models for a direct answer instead of an empty
    # "response" with everything in the thinking field.
    d = _post("/api/generate", {
        "model": model, "system": system, "prompt": prompt, "stream": False,
        "keep_alive": alive, "think": False,
        "options": {"temperature": temperature, "top_p": 0.92, "num_predict": num_predict,
                    "repeat_penalty": 1.1},
    }, 120)
    return d.get("response", "") if isinstance(d, dict) else ""


def model_resident(model):
    """Ask /api/ps (no GPU work) whether the model is loaded right now."""
    want = model if ":" in model else model + ":latest"
    try:
        with urllib.request.urlopen(f"{OLLAMA}/api/ps", timeout=3) as r:
            running = json.loads(r.read(1 << 20)).get("models") or []
    except Exception:
        return False
    return any(want in (m.get("name"), m.get("model")) for m in running)


def unload(model):
    """Free the VRAM: keep_alive 0, no prompt. Checks /api/ps first so it never loads the model."""
    if not model_resident(model):
        return False
    try:
        _post("/api/generate", {"model": model, "keep_alive": 0}, 15)
        return True
    except OllamaError as e:
        say(f"unload failed: {e}", "warning")
        return False


# ------------------------------------------------------------------ lines

def persona_name(text=None):
    """The persona's name from its "You are Name" line, or None if it has none."""
    if text is None:
        text = text_file(CONF_DIR / "persona.md", 4000, 40) or FALLBACK_PERSONA
    m = re.search(r"\bYou are ([A-Z][\w'-]*)", text)
    return m.group(1) if m else None


def clean(text, name=None):
    """Tidy one model line. Strips a leading "Name:" label for the persona name
    (None looks it up; "" means none) and the generic "familiar"/"line N" labels."""
    if name is None:
        name = persona_name()
    labels = ([re.escape(name)] if name else []) + ["familiar", r"line \d+"]
    text = re.sub(r"^\s*(?:\d+[.):]|[-*•])\s*", "", text)
    text = re.sub(r"[\x00-\x1f<>]", "", text)
    text = text.strip(" \"'`*").replace("!", ".")
    text = re.sub(r"^(?:" + "|".join(labels) + r")\s*:\s*", "", text, flags=re.I)
    text = text.strip()
    return text[:1].upper() + text[1:]


WORD = re.compile(r"[a-zа-яё0-9']+", re.I)
STAT_LINE = re.compile(r"^\W*(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s+"
                       r"(minutes?|hours?|prompts?|windows?|songs?)\b", re.I)


def words(s):
    return set(WORD.findall(s.lower()))


def jaccard(a, b):
    """|a & b| / |a | b| for two word sets (0 when either is empty)."""
    return len(a & b) / len(a | b) if a and b else 0.0


def similar(a, b):
    """Two lines share more than half of all their words."""
    return jaccard(words(a), words(b)) > 0.5


# ------------------------------------------------------------ topic memory

STOPWORDS = frozenset("""
a about above after again against all almost also always am among an and another any are around as at
away back be because been before being below between both but by can could did do does doing done down
during each either enough even ever every few for from further get gets getting give go goes going gone
got had has have having he her here hers him his how however i if in into is it its itself just keep
kind know last least less let like little lot made make makes many may me might more most much must my
near need never new next no nor not now of off often old on once one only or other our out over own
part per perhaps quite rather really right said same say says see seem seems she should since so some
something still such sure take than that the their them then there these they thing things this those
though through time to today too under until up upon us use used very want was way we well were what
when where whether which while who whom whose why will with within without would yet you your yours
long good bit day days found keeps fact facts yes others
""".split())


def keywords(text, n=6):
    """A few content words of a line: lowercase, no stopwords, no numbers, no short words."""
    out = []
    for w in WORD.findall(str(text or "").lower()):
        w = w.strip("'")
        if w.endswith("'s"):
            w = w[:-2]
        if len(w) < 3 or w in STOPWORDS or any(c.isdigit() for c in w) or w in out:
            continue
        out.append(w)
    return out[:n]


def overlap(a, b):
    """(shared keywords, share of the shorter list) for two keyword lists."""
    a, b = set(a), set(b)
    if not a or not b:
        return 0, 0.0
    inter = len(a & b)
    return inter, inter / min(len(a), len(b))


def topic_clash(kw, topics):
    """True if keywords `kw` overlap strongly with a remembered topic:
    at least 2 shared words that make up 40%+ of the shorter list."""
    for t in topics:
        inter, coeff = overlap(kw, t.get("k") or [])
        if inter >= 2 and coeff >= 0.4:
            return True
    return False


def load_topics(limit=None, now=None):
    """Remembered topics (newest last), without expired or malformed entries."""
    now = time.time() if now is None else now
    data = read_json(TOPICS_FILE)
    out = []
    for t in data if isinstance(data, list) else []:
        if isinstance(t, dict) and isinstance(t.get("k"), list) and (num(t.get("at")) or 0) > now - TOPIC_TTL:
            out.append({"k": [str(w)[:30] for w in t["k"][:8]], "at": int(num(t["at"]))})
    lim = DEFAULTS["topic_memory"] if limit is None else limit
    return out[-lim:] if lim > 0 else []


def remember_topic(line, mode, limit, now=None):
    """Store the keywords of a shown line in topics.json. Status lines (system
    numbers) aren't topics; topic_memory = 0 turns the memory off."""
    if limit <= 0 or mode == "status":
        return
    kw = keywords(line)
    if not kw:
        return
    now = time.time() if now is None else now
    items = load_topics(limit, now) + [{"k": kw, "at": int(now)}]
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    write_json(TOPICS_FILE, items[-limit:])


def acceptable(line, history, disliked):
    if not line or len(line) < 12 or len(line) > MAX_LEN or "?" in line:
        return False
    if STAT_LINE.search(line) or re.match(r"^(just|ah|looks like)\b", line, re.I):
        return False
    if any(similar(line, h) for h in history) or any(similar(line, d) for d in disliked):
        return False
    return True


def norm_reasons(reasons):
    """Reasons as (kind, text); plain strings are accepted too."""
    return [r if isinstance(r, tuple) else ("event", str(r)) for r in reasons or []]


def steer_of(reasons):
    """(kind, text, mode) of the strongest steering reason, or None."""
    for kind in STEER:
        for k, text in reasons:
            if k == kind:
                return k, text, STEER[kind]
    return None


def line_prompt(cfg, s, log, reasons, history, topics=None):
    """Everything generate() sends for the candidate call (also printed by --dry-run)."""
    reasons = norm_reasons(reasons)
    steer = steer_of(reasons)
    texts = [t for _, t in reasons]
    mode = steer[2] if steer else choose_mode(cfg, texts)
    if mode == "status" and not status_facts(s.get("sys")):
        mode = "nudge" if steer else "tangent"   # no system stats to report
    persona = text_file(CONF_DIR / "persona.md", 4000, 40) or FALLBACK_PERSONA
    me = text_file(CONF_DIR / "about.md", 2000, 15)
    liked = rated_lines(CONF_DIR / "liked.md", 12)
    disliked = rated_lines(CONF_DIR / "disliked.md", 30)
    hist = [h["line"] for h in history]
    n = cfg_num(cfg, "candidates", 1, 8)
    if topics is None:
        topics = load_topics(cfg_num(cfg, "topic_memory", 0, 100))
    system = persona + "\n\n" + FORMAT_RULES

    # the steering reason always makes it into the prompt, then the newest others
    others = [t for t in texts if not steer or t != steer[1]]
    reasons_shown = ([steer[1]] if steer else []) + others[-(3 if steer else 4):]
    parts = []
    if me:
        parts.append(f"About the user:\n{me}")
    ctx = context_files(mode)
    if ctx:
        parts.append(f"Background notes:\n{ctx}")
    parts.append(f"What's on the desktop right now:\n{describe(s, log)}")
    if mode == "status":
        parts.append("Exact system numbers (use them in this line):\n" + status_facts(s.get("sys")))
    parts.append("What just happened: " + ("; ".join(reasons_shown) if reasons_shown else "nothing in particular"))
    if steer:
        parts.append(f"This line should be about: {steer[1]}. {STEER_HINT[mode]}")
    if liked:
        parts.append("Lines the user liked (hints at what they enjoy; copy neither the lines nor any teasing tone):\n" + "\n".join(f"- {l}" for l in liked))
    if disliked:
        parts.append("Lines the user hated (avoid anything like these):\n" + "\n".join(f"- {l}" for l in disliked[-10:]))
    parts.append("Your recent lines (don't repeat or paraphrase):\n" + ("\n".join(f"- {h}" for h in hist[-6:]) or "- none"))
    if topics and mode != "status":
        parts.append("Avoid these recent topics: " + "; ".join(" ".join(t["k"][:3]) for t in topics[-8:]))
    parts.append(f"Kind of line this time: {mode.upper()}. {MODES[mode]}")
    parts.append(f"Write {n} different candidate lines, one per line, nothing else.")
    return {"mode": mode, "system": system, "prompt": "\n\n".join(parts), "n": n,
            "steer": steer[0] if steer else "", "topics": topics,
            "liked": liked, "disliked": disliked, "hist": hist}


JUDGE_SYSTEM = "You are a careful, kind editor."


def judge_prompt(good, liked):
    taste = ("\nLines the user liked, for reference (their topics and warmth, never teasing):\n" + "\n".join(f"- {l}" for l in liked[-6:])) if liked else ""
    return ("You score lines for a warm, helpful desktop familiar. A good line is useful, interesting or "
            "encouraging, specific, true and natural. A line that jokes about, teases or mocks the user or "
            "what they do scores 1, and dull lines that just describe the screen score low." + taste
            + "\n\nCandidates:\n" + "\n".join(f"{i + 1}. {c}" for i, c in enumerate(good))
            + "\n\nScore every candidate from 1 (weak) to 10 (excellent). Reply with only index:score "
              "pairs separated by spaces, e.g. \"1:7 2:4\", nothing else.")


SCORE_PAIR = re.compile(r"(?<![\d.])(\d{1,2})\s*(?::|=|->|\)|-|–|\.(?!\d))\s*(\d{1,2}(?:\.\d+)?)(?:\s*/\s*10)?")


def parse_scores(text, n):
    """The judge's reply -> {index (1-based): score 0-10}. Accepts "1:7 2:4",
    "1 = 7", "1) 7/10", "1. 7" and one-per-line forms; a bare list of exactly n
    numbers ("7 4 9") is read in order. Out-of-range entries are dropped."""
    text = str(text or "")
    scores = {}
    for i, v in SCORE_PAIR.findall(text):
        i, v = int(i), float(v)
        if 1 <= i <= n and 0 <= v <= 10 and i not in scores:
            scores[i] = v
    if not scores:
        nums = [float(x) for x in re.findall(r"(?<![\d.])\d{1,2}(?:\.\d+)?(?![\d.])", text)]
        if n > 1 and len(nums) == n and all(0 <= v <= 10 for v in nums):
            scores = {i + 1: v for i, v in enumerate(nums)}
    return scores


def pick_best(good, scores, min_score, forced):
    """(line or None, best score). Equal scores: the earlier candidate wins.
    Below min_score nothing is said unless forced (a click), which gets the
    best anyway. With no scores at all the first candidate is used."""
    if not good:
        return None, None
    best_i = max(range(len(good)), key=lambda i: (scores.get(i + 1, -1), -i))
    best = scores.get(best_i + 1)
    if best is None:
        return good[0], None
    if best < min_score and not forced:
        return None, best
    return good[best_i], best


def fmt_score(v):
    return "?" if v is None else f"{v:g}"


def generate(cfg, s, log, reasons, history, forced):
    """One attempt: candidates, filters, judge. Returns (line or None, mode, note for the log)."""
    p = line_prompt(cfg, s, log, reasons, history)
    mode, n, hist, liked, disliked = p["mode"], p["n"], p["hist"], p["liked"], p["disliked"]
    alive = keep_alive(cfg)
    dbg(f"system prompt:\n{p['system']}\nprompt ({mode}):\n{p['prompt']}")
    raw = ollama(cfg["model"], p["system"], p["prompt"], 60 * n, 1.0, alive, f"{n} {mode} candidates")
    dbg(f"candidates:\n{raw}")

    name = persona_name() or ""
    cands = [clean(l, name) for l in raw.splitlines()]
    good = [c for c in dict.fromkeys(cands) if acceptable(c, hist, disliked)]
    if mode != "status":
        fresh = [c for c in good if not topic_clash(keywords(c), p["topics"])]
        if len(fresh) < len(good):
            say(f"dropped {len(good) - len(fresh)} candidate(s) on a recent topic")
        good = fresh
    if not good:
        fallback = sorted((c for c in cands if c and len(c) >= 12), key=len)
        if not (forced and fallback):
            return None, mode, "nothing passed the filters"
        line = fallback[0]
        return (line if len(line) <= MAX_LEN else line[:MAX_LEN - 1].rsplit(" ", 1)[0] + "…"), mode, "fallback"
    if n == 1:
        return good[0], mode, "single candidate, not scored"

    reply = ollama(cfg["model"], JUDGE_SYSTEM, judge_prompt(good, liked), 8 * len(good) + 8, 0.2, alive, "score")
    dbg(f"judge reply: {reply!r}")
    scores = parse_scores(reply, len(good))
    if not scores:
        say("judge reply unreadable, using the first candidate", "warning")
    min_score = cfg_num(cfg, "min_score", 0, 10)
    line, best = pick_best(good, scores, min_score, forced)
    if line is None:
        return None, mode, f"skipped: weak candidates (best {fmt_score(best)})"
    weak = best is not None and best < min_score
    return line, mode, f"score {fmt_score(best)}" + (" (below min_score, shown on request)" if weak else "")


# ------------------------------------------------------------ tell me more

MORE_RULES = """The user asked you to say a little more about your last line.
Write 2 to 4 short sentences that explain or expand on it: factual, kind and useful, in your persona's voice.
Only state things you are confident are true; if you are unsure, say "I'm not sure" rather than inventing anything.
Never joke about, tease or mock the user or what they do. No questions, no emojis, no exclamation marks, no lists, no headings."""


def more_prompt(cfg, line, mode=""):
    """(system, prompt) for a "tell me more" request about `line`."""
    persona = text_file(CONF_DIR / "persona.md", 4000, 40) or FALLBACK_PERSONA
    me = text_file(CONF_DIR / "about.md", 2000, 15)
    parts = []
    if me:
        parts.append(f"About the user:\n{me}")
    parts.append(f"Your last line{f' (a {mode} line)' if mode else ''}:\n{line}")
    parts.append("Say a little more about it in 2 to 4 sentences, nothing else.")
    return persona + "\n\n" + MORE_RULES, "\n\n".join(parts)


def clean_more(raw):
    """Plain prose: no control characters or markup, questions dropped, at most
    4 sentences and MORE_LEN characters."""
    text = re.sub(r"[\x00-\x1f<>]+", " ", str(raw or ""))
    text = re.sub(r"(\*\*|__|`|^#+\s*)", "", text)
    text = re.sub(r"\s+", " ", text).strip().replace("!", ".")
    sentences = [s.strip() for s in re.split(r"(?<=[.?…])\s+", text) if s.strip()]
    kept = [s for s in sentences if not s.endswith("?")][:4]
    out = " ".join(kept)
    if len(out) > MORE_LEN:
        out = out[:MORE_LEN - 1].rsplit(" ", 1)[0] + "…"
    return out


def tell_more(cfg, line, mode=""):
    system, prompt = more_prompt(cfg, line, mode)
    raw = ollama(cfg["model"], system, prompt, 260, 0.5, keep_alive(cfg), "tell me more")
    return clean_more(raw) or "I'm not sure what else to add about that one."


# ------------------------------------------------------------ self-refresh

SELF_REFRESH_SYSTEM = ("You write short factual notes. Only state facts you are highly confident are true. "
                       "Prefer well-known, verifiable facts. No opinions, no jokes, no speculation.")


def self_refresh_prompt(log):
    """Prompt for the occasional self-refresh, or None if there's nothing to go on."""
    about = text_file(CONF_DIR / "about.md", 2000, 15)
    interests = text_file(CONF_DIR / "context" / "interests.md", 1500, 12)
    projects = text_file(CONF_DIR / "context" / "projects.md", 1500, 12)
    day = log.summary()
    if not (about or interests or projects):
        return None
    parts = []
    if about:
        parts.append(f"About the user:\n{about}")
    if interests:
        parts.append(f"Their interests:\n{interests}")
    if projects:
        parts.append(f"Their projects:\n{projects}")
    if day:
        parts.append(f"Their day so far: {day}")
    parts.append("Write 4 to 6 short tangent seeds: surprising but TRUE facts connected to these interests "
                 "and projects, which a witty companion could later bring up. Only facts you are highly "
                 "confident are true; prefer well-known, verifiable facts over obscure ones; no opinions, "
                 "no advice, no URLs, nothing about the user personally. One fact per line, under 140 "
                 "characters, no numbering, nothing else.")
    return "\n\n".join(parts)


URL_RE = re.compile(r"(https?://|www\.|\b[\w-]+\.(com|org|net|io|dev)/)", re.I)


def validate_seeds(raw):
    """Clean the model's seed lines; [] if fewer than 2 survive."""
    out = []
    for line in raw.splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        prev = None
        while prev != s:   # "1. - **foo**" -> "foo"
            prev = s
            s = re.sub(r"^\s*(?:\(?\d+[.):]|[-*•–])\s*", "", s).strip()
            s = s.strip(" \"'`*“”‘’").strip()
        if len(s) < 12 or len(s) > 160 or URL_RE.search(s):
            continue
        if s not in out:
            out.append(s)
        if len(out) == 6:
            break
    return out if len(out) >= 2 else []


def self_refresh_due(cfg):
    r = cfg.get("refresh") or {}
    if not r.get("self_refresh"):
        return False
    try:
        hours = max(1.0, float(r.get("self_refresh_hours", 24)))
    except (TypeError, ValueError):
        hours = 24.0
    try:
        last = float(SELF_REFRESH_STAMP.read_text().strip())
    except (OSError, ValueError):
        return True
    return time.time() - last >= hours * 3600


def self_refresh(cfg, log):
    """Ask the local model for a few tangent seeds and write context/self-fresh.md.
    Never touches fresh.md (that one belongs to the frontier refresh)."""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    SELF_REFRESH_STAMP.write_text(str(int(time.time())))   # stamped first: one attempt per period
    prompt = self_refresh_prompt(log)
    if not prompt:
        say("self-refresh skipped: no about.md / interests.md / projects.md to go on")
        return False
    try:
        raw = ollama(cfg["model"], SELF_REFRESH_SYSTEM, prompt, 500, 0.4, keep_alive(cfg), "self-refresh")
    except OllamaError:
        try:   # Ollama trouble: try again in about an hour rather than a whole period
            hours = max(1.0, float((cfg.get("refresh") or {}).get("self_refresh_hours", 24)))
        except (TypeError, ValueError):
            hours = 24.0
        SELF_REFRESH_STAMP.write_text(str(int(time.time() - hours * 3600 + 3600)))
        raise
    seeds = validate_seeds(raw)
    if not seeds:
        say("self-refresh: fewer than 2 usable seeds, kept the previous file")
        return False
    SELF_FRESH_FILE.parent.mkdir(parents=True, exist_ok=True)
    tmp = SELF_FRESH_FILE.with_suffix(".tmp")
    tmp.write_text(SELF_FRESH_HEADER + "\n" + "\n".join(seeds) + "\n")
    tmp.replace(SELF_FRESH_FILE)
    say(f"self-refresh: wrote {len(seeds)} seeds to {SELF_FRESH_FILE.name}")
    return True


# --------------------------------------------------------------------- main

_run = {"status": "ok", "model": "", "error": None, "fails": 0, "retry_at": 0.0,
        "present": True, "quiet": False, "more": None, "flags": None, "written": 0.0}
STATE_HEARTBEAT = 60      # state.json is rewritten at least this often (imp doctor checks it)


def state_flags():
    """The flags the widget shows. Compared each tick so state.json is rewritten
    when one of them changes, even without a new line."""
    muted, until = mute_state()
    return {"present": bool(_run["present"]), "quiet": bool(_run["quiet"]),
            "muted": muted, "muted_until": until}


def write_state(history, status=None):
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    last = history[-1] if history else {}
    flags = state_flags()
    _run["flags"] = flags
    write_json(STATE_FILE, {
        "line": last.get("line", ""), "at": last.get("at", 0), "mode": last.get("mode", ""),
        "rating": last.get("rating", ""), "status": status or _run["status"],
        **flags, "more": _run["more"], "model": _run["model"], "version": VERSION,
        "updated": int(time.time()), "history": history[-HISTORY:]})
    _run["written"] = time.time()


def thinking(history):
    """Tell the widget a generation call is about to start."""
    _run["status"] = "thinking"
    write_state(history)


def load_more():
    """The last "tell me more" answer from a previous run, if it looks sane."""
    m = (read_json(STATE_FILE) or {}).get("more")
    if isinstance(m, dict) and isinstance(m.get("for"), str) and isinstance(m.get("text"), str):
        return {"for": m["for"], "text": m["text"][:MORE_LEN], "at": int(num(m.get("at")) or 0)}
    return None


def ollama_ok():
    if _run["error"]:
        say("ollama is answering again")
    _run.update(status="ok", error=None, fails=0, retry_at=0.0)


def ollama_failed(err, gap):
    """Log once per new error, then back off: 2x, 4x, 8x the gap, capped at BACKOFF_MAX."""
    _run["fails"] += 1
    wait = min(BACKOFF_MAX, max(TICK, gap) * 2 ** min(_run["fails"], 6))
    if err != _run["error"]:
        say(f"{err}; retrying with backoff", "warning")
    _run.update(status=f"error: {err}", error=err, retry_at=time.time() + wait)


def rate(history, kind):
    if not history or history[-1].get("rating") == kind:
        return False
    line = history[-1]["line"]
    CONF_DIR.mkdir(parents=True, exist_ok=True)
    other = CONF_DIR / ("disliked.md" if kind == "like" else "liked.md")
    try:  # changed your mind: take it out of the other list
        kept = [l for l in other.read_text().splitlines() if l.strip() != f"- {line}"]
        other.write_text("\n".join(kept) + "\n")
    except FileNotFoundError:
        pass
    with open(CONF_DIR / ("liked.md" if kind == "like" else "disliked.md"), "a") as f:
        f.write(f"- {line}\n")
    history[-1]["rating"] = kind
    return True


def load_history():
    old = read_json(STATE_FILE) or {}
    return [h for h in old.get("history", []) if isinstance(h, dict) and "line" in h][-HISTORY:]


def boot_time():
    """Unix time the system booted, from /proc/stat (0 if unknown)."""
    try:
        for ln in open("/proc/stat"):
            if ln.startswith("btime "):
                return float(ln.split()[1])
    except (OSError, ValueError):
        pass
    return 0.0


def clear_stale_mute():
    """A mute only lasts until reboot: drop a muted file written before this boot.
    Restarting the service (not the machine) keeps the mute."""
    bt = boot_time()
    try:
        if bt and MUTE_FILE.stat().st_mtime < bt:
            MUTE_FILE.unlink(missing_ok=True)
            say("mute from before reboot cleared")
    except FileNotFoundError:
        pass
    except OSError:
        pass


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    clear_stale_mute()
    history = load_history()
    log = DayLog()
    watch = Watcher(log)
    last_attempt, pending, urgent = 0.0, [], False
    last_save, last_more = 0.0, 0.0
    was_present, away_note = None, 0.0
    maybe_loaded = True     # a previous run may have left the model resident
    cfg = config()
    _run.update(model=cfg["model"], present=not IDLE_FILE.exists(), quiet=in_quiet_hours(cfg),
                more=load_more())
    write_state(history)
    say(f"started {VERSION} (model {cfg['model']}, config {CONF_DIR})")

    while True:
        cfg = config()
        _log["debug"] = debug_enabled(cfg)
        _run["model"] = cfg["model"]
        cur = snapshot(cfg, log)
        log.tick(cur, TICK)
        ev, ev_urgent = watch.events(cur, cfg)
        # Reasons only steer the next scheduled attempt; they never add one.
        pending = merge_reasons(pending, ev)
        urgent = urgent or ev_urgent

        present = cur["present"]
        if present != was_present:
            say(f"present ({cur['presence']})" if present else "away, skipping ollama")
            if not present:
                pending = []        # stale by the time the user is back
            was_present, away_note = present, time.time()
        elif not present and time.time() - away_note > AWAY_NOTE_EVERY:
            say("still away, no ollama calls")
            away_note = time.time()

        quiet_hours = in_quiet_hours(cfg)
        _run.update(present=present, quiet=quiet_hours)
        if state_flags() != _run["flags"] or time.time() - _run["written"] >= STATE_HEARTBEAT:
            write_state(history)    # presence, quiet hours or mute changed, or the heartbeat
        muted = _run["flags"]["muted"]

        # "Tell me more" is user initiated, so it runs even while away, muted or in
        # quiet hours, like a poke, but at most once every MORE_EVERY seconds. A
        # request that comes too soon waits in place until it's allowed.
        if MORE_FILE.exists() and time.time() - last_more >= MORE_EVERY:
            MORE_FILE.unlink(missing_ok=True)
            last_more = time.time()
            if history:
                target = history[-1]
                maybe_loaded = True
                say("tell me more…")
                thinking(history)
                try:
                    text = tell_more(cfg, target["line"], target.get("mode", ""))
                    ollama_ok()
                    _run["more"] = {"for": target["line"], "text": text, "at": int(time.time())}
                    say(f"more: {text}")
                    write_state(history)
                except OllamaError as e:
                    ollama_failed(str(e), cfg["gap_seconds"])
                    write_state(history)
                except Exception as e:
                    say(f"tell me more failed: {type(e).__name__}: {e}", "err")
                    _run["status"] = "ok" if not _run["error"] else f"error: {_run['error']}"
                    write_state(history, status=f"error: {type(e).__name__}")

        poked = POKE_FILE.exists()
        POKE_FILE.unlink(missing_ok=True)
        for kind, path in (("like", LIKE_FILE), ("dislike", DISLIKE_FILE)):
            if path.exists():
                path.unlink(missing_ok=True)
                if rate(history, kind):
                    if kind == "dislike":
                        history.pop()       # take it off the bar
                        poked = True        # and say something better
                    write_state(history)

        # Present + not muted + outside quiet hours: one attempt every gap_seconds,
        # counted from the previous attempt's start. A welcome-back may come sooner.
        # Otherwise only a poke reaches Ollama. generate() runs inline, so calls never overlap.
        # While Ollama is failing, automatic attempts wait for the backoff; pokes don't.
        now = time.time()
        since = now - last_attempt
        auto = present and not muted and not quiet_hours
        backing_off = now < _run["retry_at"]
        should = poked or (auto and not backing_off
                           and ((urgent and since >= RETURN_GAP) or since >= cfg["gap_seconds"]))
        if should:
            last_attempt = now          # stamped at the start so a slow call can't chain another
            maybe_loaded = True
            kinds = ", ".join(dict.fromkeys(k for k, _ in pending))   # kinds only: no titles in the log
            say(("poked, generating…" if poked else "present, generating…") + (f" (reasons: {kinds})" if kinds else ""))
            thinking(history)
            try:
                line, mode, note = generate(cfg, cur, log, pending, history, forced=poked)
                ollama_ok()
                if line:
                    history.append({"line": line, "at": int(now), "mode": mode})
                    history = history[-HISTORY:]
                    remember_topic(line, mode, cfg["topic_memory"])
                    say(f"{mode}: {line} ({note})")
                else:
                    say(f"{mode}: {note} ({time.time() - now:.0f}s)")
                write_state(history)
            except OllamaError as e:
                ollama_failed(str(e), cfg["gap_seconds"])
                write_state(history)
            except Exception as e:
                say(f"generate failed: {type(e).__name__}: {e}", "err")
                _run["status"] = "ok" if not _run["error"] else f"error: {_run['error']}"
                write_state(history, status=f"error: {type(e).__name__}")
            pending, urgent = [], False
        elif auto and not backing_off and self_refresh_due(cfg):
            # Occasional, opt-in: a separate inline call, never in the same tick as a line.
            maybe_loaded = True
            try:
                self_refresh(cfg, log)
                ollama_ok()
            except OllamaError as e:
                ollama_failed(str(e), cfg["gap_seconds"])
                write_state(history)
            except Exception as e:
                say(f"self-refresh failed: {type(e).__name__}: {e}", "err")

        # Not going to speak automatically: free the VRAM once, on the transition.
        if maybe_loaded and not auto:
            why = "away" if not present else "quiet hours" if quiet_hours else "muted"
            say(f"unloaded model ({why})" if unload(cfg["model"]) else f"model not resident ({why})")
            maybe_loaded = False

        if now - last_save > 60:
            log.save()
            last_save = now
        time.sleep(TICK)


def dry_run():
    """Print the snapshot and the exact prompts for one line. No Ollama calls, no writes.
    Prints window titles and prompts, like debug mode does (it's run by hand)."""
    _log["debug"] = True
    cfg = config()
    log = DayLog(readonly=True)
    s = snapshot(cfg, log)
    reasons, _ = Watcher(log).events(s, cfg)
    history = load_history()
    p = line_prompt(cfg, s, log, reasons, history)
    ctx = [p_.name for p_ in user_context_files()]
    r = cfg.get("refresh") or {}

    def section(title, body):
        print(f"\n===== {title} =====\n{body}")

    print(f"omarchy-imp {VERSION} --dry-run (no Ollama calls, nothing written)")
    print(f"config dir:   {CONF_DIR}" + ("" if (CONF_DIR / "config.toml").exists() else "  (no config.toml, using defaults)"))
    print(f"cache dir:    {OUT_DIR}")
    print(f"ollama:       {OLLAMA}   model: {cfg['model']}")
    print(f"persona:      {'persona.md' if text_file(CONF_DIR / 'persona.md') else 'built-in fallback'}")
    print(f"about.md:     {'yes' if text_file(CONF_DIR / 'about.md') else 'no'}")
    print(f"context:      {', '.join(ctx) if ctx else 'none'}")
    if user_fresh_body():
        fresh_src = "user fresh.md"
    elif bundled_fresh_path():
        n = len(fact_lines(bundled_fresh_path()))
        fresh_src = f"bundled defaults ({n} facts; used when fresh.md is missing or empty)"
    else:
        fresh_src = "none"
    print(f"fresh seeds:  {fresh_src}")
    try:   # read-only: an expired timed mute is reported, not deleted
        muted, until = parse_mute(MUTE_FILE.read_text(errors="replace")[:64], time.time())
    except OSError:
        muted, until = False, 0
    muted_txt = f"until {datetime.fromtimestamp(until):%H:%M}" if until else str(muted)
    print(f"present:      {s['present']} ({s['presence']})   quiet hours: {in_quiet_hours(cfg)}   "
          f"muted: {muted_txt}")
    print(f"cadence:      every {cfg['gap_seconds']:.0f}s while present, {p['n']} candidates, "
          f"min_score {cfg['min_score']}, topic memory {cfg['topic_memory']} ({len(p['topics'])} remembered)")
    trig, temps = cfg["triggers"], s["temps"]
    na = lambda v: "n/a" if v is None else f"{v}C"
    print(f"triggers:     focus change {'on' if trig.get('focus_change') else 'off'}, "
          f"build errors {'on' if trig.get('build_errors') else 'off'}, "
          f"CPU {na(temps['cpu'])} (alert at {trig['cpu_temp_c'] or 'off'}), "
          f"GPU {na(temps['gpu'])} (alert at {trig['gpu_temp_c'] or 'off'})")
    print(f"debug:        {debug_enabled(cfg)} (dry run prints titles and prompts regardless)")
    print(f"self-refresh: {'on, every %sh' % r.get('self_refresh_hours', 24) if r.get('self_refresh') else 'off'}"
          + (" (skipped in dry run)" if r.get("self_refresh") else ""))
    f, st = s["focus"], s.get("sys") or {}
    gpu_txt = "n/a (no nvidia-smi)" if not st.get("gpu") else f"{st['gpu'].get('util')}% util"
    section("snapshot (raw signals; the prompt below shows what the model is told)", "\n".join([
        f"focus:    {f['app'] or '-'} | {f['title'] or '-'}"
        + (f" | git {f['project']} ({f['branch'] or '?'})" if f["project"] else ""),
        f"song:     {(s['song']['title'] + ' / ' + s['song']['artist']) if s['song'] else '-'}",
        f"pages:    {len(s['pages'])}   windows: {s['window_count']}   workspaces: {s['workspace_count']}",
        f"commits:  {len(s['commits'])} today   notes: {len(s['notes'])}   updates: "
        f"{'n/a' if s['updates'] is None else s['updates']}",
        f"theme:    {s['theme'] or '-'}   load: {s['load']}   agents: {', '.join(s['agents']) or '-'}",
        f"system:   cpu {'n/a (first sample)' if st.get('cpu') is None else str(st['cpu']) + '%'}  ram {st.get('ram_used', '-')}/{st.get('ram_total', '-')} GiB  "
        f"gpu {gpu_txt}" if st else "system:   off",
        f"day log:  {log.summary() or '-'}",
    ]))
    section("events", "; ".join(f"[{k}] {t}" for k, t in reasons) or "none")
    section("system prompt", p["system"])
    section(f"prompt ({p['mode']}{', steered by ' + p['steer'] if p['steer'] else ''}, {p['n']} candidates, num_predict {60 * p['n']}, keep_alive {keep_alive(cfg)})",
            p["prompt"])
    if p["n"] > 1:
        section(f"judge (system: {JUDGE_SYSTEM!r}; scores every candidate that passes the filters; "
                f"below min_score {cfg['min_score']} the turn stays silent unless it was a click)",
                judge_prompt(["<candidate 1>", "<candidate 2>"], p["liked"]))
    return 0


def once():
    """Generate one line now, write state, exit. Needs Ollama."""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    cfg = config()
    _log["debug"] = debug_enabled(cfg)
    _run["model"] = cfg["model"]
    log = DayLog()
    s = snapshot(cfg, log)
    reasons, _ = Watcher(log).events(s, cfg)
    history = load_history()
    _run.update(present=s["present"], quiet=in_quiet_hours(cfg), more=load_more())
    thinking(history)
    try:
        line, mode, note = generate(cfg, s, log, reasons, history, forced=True)
    except OllamaError as e:
        _run["status"] = f"error: {e}"
        write_state(history)
        say(str(e))
        return 1
    _run["status"] = "ok"
    if line:
        history.append({"line": line, "at": int(time.time()), "mode": mode})
        remember_topic(line, mode, cfg["topic_memory"])
    write_state(history[-HISTORY:])
    print(f"{mode}: {line} ({note})" if line else f"{mode}: {note}")
    return 0 if line else 1


def cli(argv=None):
    ap = argparse.ArgumentParser(prog="imp.py", description="The omarchy-imp service.")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--dry-run", action="store_true",
                   help="print the snapshot and the prompts for one line; no Ollama calls")
    g.add_argument("--once", action="store_true", help="generate one line, write state, exit")
    g.add_argument("--version", action="store_true", help="print the version")
    a = ap.parse_args(argv)
    if a.version:
        print(f"omarchy-imp {VERSION}")
        return 0
    if a.dry_run:
        return dry_run()
    if a.once:
        return once()
    try:
        main()
    except KeyboardInterrupt:
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(cli())
