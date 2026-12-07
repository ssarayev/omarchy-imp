#!/usr/bin/env bash
# omarchy-imp installer. User-level only, idempotent, never uses sudo.
# Usage: ./install.sh [--add-widget] [--no-service] [--model NAME] [--pull] [--yes] [--force] [--dry-run]
set -euo pipefail

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONFIG_DIR=${IMP_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-imp}
PLUGIN_ID=io.github.ssarayev.imp
OLD_PLUGIN_ID=imp   # plugin id used before the marketplace layout; migrated below
PLUGINS_ROOT=$HOME/.config/omarchy/plugins
PLUGIN_DIR=${IMP_PLUGIN_DIR:-$PLUGINS_ROOT/$PLUGIN_ID}
OLD_PLUGIN_DIR=$PLUGINS_ROOT/$OLD_PLUGIN_ID
UNIT_DIR=${IMP_UNIT_DIR:-$HOME/.config/systemd/user}
BIN_DIR=${IMP_BIN_DIR:-$HOME/.local/bin}
OMARCHY_DIR=$HOME/.config/omarchy
SHELL_JSON=$OMARCHY_DIR/shell.json
OLLAMA_URL=${IMP_OLLAMA:-http://127.0.0.1:11434}
DEFAULT_MODEL=gemma3:12b

ADD_WIDGET=0 NO_SERVICE=0 YES=0 DRY=0 PULL=0 FORCE=0 MODEL_ARG=""

usage() {
  cat <<EOF
Install omarchy-imp for the current user.

  --add-widget   add {"id":"$PLUGIN_ID"} to the start of bar.layout.right in shell.json (backup first)

If $PLUGIN_DIR is a git checkout of this repo (from 'omarchy plugin add'),
it is used in place: nothing is copied over it and the service runs its plugin/imp.py.
An older install under the plugin id "$OLD_PLUGIN_ID" is migrated: its bar entry is renamed
(settings kept, shell.json backed up first) and its plugin dir is removed if it is clearly ours.
  --no-service   don't enable/start imp.service
  --model NAME   model for a newly created config.toml (default $DEFAULT_MODEL)
  --pull         run 'ollama pull' for a missing model without asking
  --yes          don't ask questions (never pulls unless --pull is also given)
  --force        replace an imp launcher or imp.service that omarchy-imp did not install,
                 after backing it up to NAME.bak.TIMESTAMP (without it, the install stops)
  --dry-run      print what would happen, change nothing
  -h, --help     this help

Paths (env overrides): IMP_CONFIG_DIR=$CONFIG_DIR
  IMP_PLUGIN_DIR=$PLUGIN_DIR
  IMP_UNIT_DIR=$UNIT_DIR
  IMP_BIN_DIR=$BIN_DIR
EOF
}

while (($#)); do
  case $1 in
    --add-widget) ADD_WIDGET=1 ;;
    --no-service) NO_SERVICE=1 ;;
    --model)
      [[ $# -ge 2 && -n $2 ]] || { echo "--model needs a name" >&2; exit 2; }
      MODEL_ARG=$2; shift ;;
    --model=*) MODEL_ARG=${1#--model=} ;;
    --pull) PULL=1 ;;
    --yes|-y) YES=1 ;;
    --force) FORCE=1 ;;
    --dry-run|-n) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
LAUNCHER=$BIN_DIR/imp
UNIT_FILE=$UNIT_DIR/imp.service

say()  { printf '%s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*" >&2; }
step() { printf '\n==> %s\n' "$*"; }

# Run a command, or just show it in --dry-run mode.
run() {
  if ((DRY)); then
    printf '  [dry-run]'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

# Copy src to dst only if dst doesn't exist.
copy_if_missing() {
  local src=$1 dst=$2
  if [[ -e $dst ]]; then
    ok "kept $dst"
  else
    run install -Dm644 "$src" "$dst"
    ((DRY)) || ok "created $dst"
  fi
}

# The id in DIR/manifest.json, or "" if there is none or it doesn't parse.
manifest_id() {
  python3 -I -c 'import json, sys
try:
    print(json.load(open(sys.argv[1])).get("id", ""))
except Exception:
    print("")' "$1/manifest.json" 2>/dev/null || true
}

# is_our_plugin DIR ID...: DIR holds the omarchy-imp service script (copied
# install: imp.py; git checkout: plugin/imp.py) and a manifest with one of the IDs.
is_our_plugin() {
  local dir=$1 f found=0 id want; shift
  [[ -d $dir ]] || return 1
  for f in "$dir/imp.py" "$dir/plugin/imp.py"; do
    if [[ -f $f ]] && grep -q 'omarchy-imp' "$f" 2>/dev/null; then found=1; break; fi
  done
  ((found)) || return 1
  id=$(manifest_id "$dir")
  for want in "$@"; do [[ $id == "$want" ]] && return 0; done
  return 1
}

# Both paths exist and resolve to the same directory.
same_dir() {
  [[ -d $1 && -d $2 ]] || return 1
  [[ $(cd "$1" && pwd -P) == "$(cd "$2" && pwd -P)" ]]
}

# is_imp_file PATH: PATH is (or links to) a launcher or unit that omarchy-imp installed:
# it carries the "Managed by omarchy-imp" marker, or the first lines every older
# launcher ("""imp: control omarchy-imp, ...) or unit (# omarchy-imp service. ...) had.
is_imp_file() {
  local top
  [[ -f $1 ]] && top=$(head -n 5 -- "$1" 2>/dev/null) &&
    grep -qE '^# Managed by omarchy-imp|^"""imp: control omarchy-imp, |^# omarchy-imp service\. ' <<<"$top"
}

# claim DST: may DST be replaced? Yes if it is missing or Imp's. Anything else is
# refused, unless --force, which backs it up first (a symlink is kept as a symlink).
claim() {
  local dst=$1 bak
  [[ -e $dst || -L $dst ]] || return 0
  is_imp_file "$dst" && return 0
  if [[ -d $dst && ! -L $dst ]]; then
    warn "$dst is a directory; move it away and re-run"; return 1
  fi
  if ((!FORCE)); then
    warn "$dst exists and was not installed by omarchy-imp; refusing to replace it."
    warn "  Move it away, or re-run with --force to back it up and replace it."
    return 1
  fi
  bak=$dst.bak.$(date +%Y%m%d-%H%M%S)
  run cp -a -- "$dst" "$bak"
  ((DRY)) || ok "backed up $dst to $bak"
}

# put_file MODE DST: write stdin to DST atomically. The data goes to a mktemp file in
# DST's directory, which is renamed over DST: a symlink at DST is replaced, never followed.
put_file() {
  local mode=$1 dst=$2 tmp
  mkdir -p -- "$(dirname -- "$dst")"
  tmp=$(mktemp -- "$(dirname -- "$dst")/.imp-install.XXXXXX")
  if cat >"$tmp" && chmod "$mode" "$tmp" && mv -fT -- "$tmp" "$dst"; then return 0; fi
  rm -f -- "$tmp"
  return 1
}

ask() {  # ask "question" -> 0 if y
  local reply
  ((YES)) && return 1
  [[ -t 0 ]] || return 1
  read -r -p "$1 [y/N] " reply || return 1
  [[ $reply == [yY]* ]]
}

((DRY)) && say "Dry run: nothing will be changed."

# ------------------------------------------------------------------ checks
step "Checking requirements"
if ! command -v python3 >/dev/null; then
  warn "python3 not found; install Python 3.11+ first"; exit 1
fi
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
  warn "python3 is $(python3 -V 2>&1); 3.11+ is required (tomllib)"; exit 1
fi
ok "$(python3 -V 2>&1)"
if [[ ! -x /usr/bin/python3 ]]; then
  warn "/usr/bin/python3 not found; the service unit uses it. Edit ExecStart in $UNIT_FILE."
fi
# Before anything is written: the launcher and the unit must be Imp's to replace.
claimed=1
claim "$LAUNCHER" || claimed=0
claim "$UNIT_FILE" || claimed=0
if ((!claimed)); then
  warn "nothing was installed"; exit 1
fi
ok "$LAUNCHER and $UNIT_FILE are free or omarchy-imp's own"
if [[ -d $OMARCHY_DIR ]]; then
  ok "Omarchy config found"
else
  warn "$OMARCHY_DIR not found; this doesn't look like Omarchy. The service will run, but the bar widget needs Omarchy's shell."
fi

# Which model? An existing config wins, then --model, then IMP_MODEL, then the default.
MODEL=""
if [[ -f $CONFIG_DIR/config.toml ]]; then
  MODEL=$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb")).get("model", ""))' \
    "$CONFIG_DIR/config.toml" 2>/dev/null || true)
  if [[ -n $MODEL_ARG && $MODEL_ARG != "$MODEL" ]]; then
    warn "--model ignored: $CONFIG_DIR/config.toml already exists (model = \"$MODEL\"); edit it there"
  fi
fi
[[ -n $MODEL ]] || MODEL=${MODEL_ARG:-${IMP_MODEL:-$DEFAULT_MODEL}}

# 0 = model present, 1 = missing, 2 = server unreachable
model_state() {
  python3 - "$OLLAMA_URL" "$1" <<'PY'
import json, sys, urllib.request
url, model = sys.argv[1].rstrip("/"), sys.argv[2]
want = model if ":" in model else model + ":latest"
try:
    with urllib.request.urlopen(url + "/api/tags", timeout=3) as r:
        tags = json.loads(r.read(1 << 20)).get("models") or []
except Exception:
    sys.exit(2)
names = {m.get("name") for m in tags} | {m.get("model") for m in tags}
sys.exit(0 if want in names else 1)
PY
}

if command -v ollama >/dev/null; then
  ok "ollama $(ollama --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+[.0-9]*' | head -n1 || true)"
  rc=0; model_state "$MODEL" || rc=$?
  case $rc in
    0) ok "model $MODEL is installed" ;;
    1)
      warn "model $MODEL is not installed. Get it with:  ollama pull $MODEL"
      if ((DRY)); then
        say "  [dry-run] would offer to run: ollama pull $MODEL"
      elif ((PULL)) || ask "Run 'ollama pull $MODEL' now?"; then
        ollama pull "$MODEL" || warn "pull failed; run it later"
      fi ;;
    *) warn "Ollama server not reachable at $OLLAMA_URL. Start it (e.g. systemctl enable --now ollama), then: ollama pull $MODEL" ;;
  esac
else
  warn "ollama not found. Install Ollama, then: ollama pull $MODEL"
fi

# ------------------------------------------------------------------ plugin
# Marketplace install: `omarchy plugin add` cloned the whole repo to PLUGIN_DIR.
# Use that checkout in place (never copy a partial install over a git checkout).
IN_PLACE=0
if same_dir "$REPO_DIR" "$PLUGIN_DIR"; then
  IN_PLACE=1
elif [[ -e $PLUGIN_DIR/.git && -f $PLUGIN_DIR/plugin/imp.py ]] && is_our_plugin "$PLUGIN_DIR" "$PLUGIN_ID"; then
  IN_PLACE=2   # a checkout at PLUGIN_DIR, but this installer runs from another clone
fi
if ((IN_PLACE)); then
  IMP_PY=$PLUGIN_DIR/plugin/imp.py
else
  IMP_PY=$PLUGIN_DIR/imp.py
fi

# An older install under the old plugin id: ours (migrate and remove), the same
# directory as this checkout or PLUGIN_DIR (keep), or someone else's (leave alone).
OLD_STATE=none
if [[ -e $OLD_PLUGIN_DIR || -L $OLD_PLUGIN_DIR ]]; then
  if same_dir "$OLD_PLUGIN_DIR" "$PLUGIN_DIR" || same_dir "$OLD_PLUGIN_DIR" "$REPO_DIR"; then
    OLD_STATE=keep
  elif is_our_plugin "$OLD_PLUGIN_DIR" "$OLD_PLUGIN_ID" "$PLUGIN_ID"; then
    OLD_STATE=ours
  else
    OLD_STATE=foreign
  fi
fi

step "Installing the plugin to $PLUGIN_DIR"
if ((IN_PLACE == 1)); then
  ok "running from the plugin checkout itself; manifest.json and BarWidget.qml are already in place"
elif ((IN_PLACE == 2)); then
  ok "$PLUGIN_DIR is a git checkout of this plugin (omarchy plugin add); using it as is"
  warn "files from $REPO_DIR are not copied there; update the checkout with: git -C $PLUGIN_DIR pull"
else
  run mkdir -p "$PLUGIN_DIR"
  run install -m644 "$REPO_DIR/manifest.json" "$PLUGIN_DIR/manifest.json"
  run install -m644 "$REPO_DIR/BarWidget.qml" "$PLUGIN_DIR/BarWidget.qml"
  run install -m644 "$REPO_DIR/plugin/imp.py" "$PLUGIN_DIR/imp.py"
  run install -m644 "$REPO_DIR/config/context/fresh.default.md" "$PLUGIN_DIR/fresh.default.md"
  ok "plugin files copied"
fi

# ------------------------------------------------------------------ config
step "Config in $CONFIG_DIR"
run mkdir -p "$CONFIG_DIR/context"
if [[ -e $CONFIG_DIR/config.toml ]]; then
  ok "kept $CONFIG_DIR/config.toml"
elif ((DRY)); then
  say "  [dry-run] would create $CONFIG_DIR/config.toml (model = \"$MODEL\")"
else
  python3 - "$REPO_DIR/config/config.example.toml" "$CONFIG_DIR/config.toml" "$MODEL" <<'PY'
import json, re, sys
src, dst, model = sys.argv[1:4]
text = open(src).read()
text = re.sub(r'^model = ".*"$', lambda m: "model = " + json.dumps(model), text, count=1, flags=re.M)
open(dst, "w").write(text)
PY
  ok "created $CONFIG_DIR/config.toml (model = \"$MODEL\")"
fi
copy_if_missing "$REPO_DIR/config/persona.md" "$CONFIG_DIR/persona.md"
copy_if_missing "$REPO_DIR/config/context/lore.example.md" "$CONFIG_DIR/context/lore.md"
# Neutral starters, only if the user has not already written these files.
copy_if_missing "$REPO_DIR/config/about.example.md" "$CONFIG_DIR/about.md"
copy_if_missing "$REPO_DIR/config/context/interests.example.md" "$CONFIG_DIR/context/interests.md"
copy_if_missing "$REPO_DIR/config/context/projects.example.md" "$CONFIG_DIR/context/projects.md"
copy_if_missing "$REPO_DIR/config/context/callbacks.example.md" "$CONFIG_DIR/context/callbacks.md"
# Do not create fresh.md here: if it is missing or empty, the bundled defaults are used.
# Reference templates: always refreshed (the service ignores *.example.md and *.default.md).
run install -m644 "$REPO_DIR/config/config.example.toml" "$REPO_DIR/config/about.example.md" \
  "$REPO_DIR/config/refresh-prompt.md" "$CONFIG_DIR/"
run install -m644 "$REPO_DIR"/config/context/*.example.md "$CONFIG_DIR/context/"
run install -m644 "$REPO_DIR/config/context/fresh.default.md" "$CONFIG_DIR/context/fresh.default.md"
ok "templates refreshed (*.example.md, fresh.default.md, refresh-prompt.md)"

# ------------------------------------------------------------------ CLI
step "Installing the imp command to $BIN_DIR"
if ((DRY)); then
  say "  [dry-run] would write $LAUNCHER"
else
  put_file 755 "$LAUNCHER" <"$REPO_DIR/bin/imp"
  ok "$LAUNCHER"
fi
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not on your PATH; add it or call $BIN_DIR/imp" ;;
esac

# ------------------------------------------------------------------ service
step "Installing $UNIT_FILE"
case $IMP_PY in
  *[[:space:]]*) warn "plugin path contains spaces; systemd's ExecStart may need quoting" ;;
esac
unit=$(<"$REPO_DIR/systemd/imp.service")
unit=${unit//@IMP_PY@/$IMP_PY}
env_lines=""
[[ -n ${IMP_CONFIG_DIR:-} ]] && env_lines+="Environment=IMP_CONFIG_DIR=$CONFIG_DIR"$'\n'
[[ -n ${IMP_CACHE_DIR:-} ]] && env_lines+="Environment=IMP_CACHE_DIR=$IMP_CACHE_DIR"$'\n'
[[ -n ${IMP_OLLAMA:-} ]] && env_lines+="Environment=IMP_OLLAMA=$IMP_OLLAMA"$'\n'
if [[ -n $env_lines ]]; then
  unit=${unit/\[Service\]$'\n'/[Service]$'\n'$env_lines}
fi
if ((DRY)); then
  say "  [dry-run] would write $UNIT_FILE with ExecStart=/usr/bin/python3 -I $IMP_PY"
else
  printf '%s\n' "$unit" | put_file 644 "$UNIT_FILE"
  ok "$UNIT_FILE"
fi

if ! command -v systemctl >/dev/null; then
  warn "systemctl not found; start the service yourself: /usr/bin/python3 -I $IMP_PY"
elif ((NO_SERVICE)); then
  run systemctl --user daemon-reload || warn "daemon-reload failed"
  ok "service installed but not enabled (--no-service). Start it: systemctl --user enable --now imp.service"
else
  run systemctl --user daemon-reload || warn "daemon-reload failed"
  run systemctl --user enable imp.service || warn "enable failed"
  # restart (not just start) so an upgrade picks up the new code
  if run systemctl --user restart imp.service; then
    ok "imp.service enabled and (re)started"
  else
    warn "could not start imp.service; see: journalctl --user -u imp"
  fi
fi

# ------------------------------------------------------------------ widget
step "Bar widget"
widget_manual() {
  say "  Add the widget in the bar settings, or put {\"id\": \"$PLUGIN_ID\"} into bar.layout.right in"
  say "  $SHELL_JSON. If it doesn't appear, reload the shell: omarchy restart shell"
}
# Rename old-id layout entries only if the old plugin dir is ours or gone; an "imp"
# entry next to someone else's "imp" plugin belongs to that plugin.
MIGRATE=1
if [[ $OLD_STATE == foreign ]]; then
  MIGRATE=0
  warn "$OLD_PLUGIN_DIR exists but doesn't look like this plugin; left it and any \"$OLD_PLUGIN_ID\" bar entry alone"
fi
if [[ ! -f $SHELL_JSON ]]; then
  if ((ADD_WIDGET)); then warn "$SHELL_JSON not found"; fi
  widget_manual
else
  rc=0
  python3 -I - "$SHELL_JSON" "$DRY" "$ADD_WIDGET" "$MIGRATE" "$PLUGIN_ID" "$OLD_PLUGIN_ID" <<'PY' || rc=$?
# exit 0: the widget is in the layout afterwards; 4: it isn't (and wasn't asked
# for); 3: shell.json doesn't parse or has no bar.layout.right list to add to.
import json, os, shutil, sys, time
path, dry, add, migrate, new, old = sys.argv[1], *(a == "1" for a in sys.argv[2:5]), *sys.argv[5:7]
try:
    data = json.load(open(path))
    layout = data["bar"]["layout"]
    assert isinstance(layout, dict)
except Exception:
    sys.exit(3)
def eid(e):
    return e if isinstance(e, str) else e.get("id") if isinstance(e, dict) else None
sections = {k: v for k, v in layout.items() if isinstance(v, list)}
present = any(eid(e) == new for sec in sections.values() for e in sec)
changes = []
if migrate:
    for k, sec in sections.items():
        out = []
        for e in sec:
            if eid(e) != old:
                out.append(e)
            elif present:  # already have the new one: drop the duplicate (allowMultiple is false)
                changes.append(f'removed a duplicate "{old}" entry from bar.layout.{k}')
            else:          # rename, keeping maxWidth, screen and any other settings
                out.append(new if isinstance(e, str) else {**e, "id": new})
                present = True
                changes.append(f'renamed "{old}" to "{new}" in bar.layout.{k}')
        sec[:] = out
bad = False
if add and not present:
    right = layout.get("right")
    if isinstance(right, list):
        right.insert(0, {"id": new})
        present = True
        changes.append(f'added {{"id": "{new}"}} to bar.layout.right')
    else:
        bad = True
if changes:
    if dry:
        print(f"  [dry-run] would back up {path}, then:")
        for c in changes:
            print(f"  [dry-run]   {c}")
    else:
        backup = f"{path}.bak.{time.strftime('%Y%m%d-%H%M%S')}"
        shutil.copy2(path, backup)
        tmp = path + ".imp-tmp"
        with open(tmp, "w") as f:
            json.dump(data, f, indent=2)
            f.write("\n")
        os.replace(tmp, path)
        for c in changes:
            print(f"  ok    {c}")
        print(f"  ok    backup: {backup}")
elif present:
    print("  ok    widget already in the bar layout")
sys.exit(3 if bad else 0 if present else 4)
PY
  case $rc in
    0) ;;
    4) widget_manual; say "  (or re-run with --add-widget)" ;;
    *) warn "shell.json doesn't parse or has no bar.layout.right list; not touched"; widget_manual ;;
  esac
fi

# ------------------------------------------------------------------ migration
case $OLD_STATE in
  ours)
    step "Removing the old plugin dir $OLD_PLUGIN_DIR (plugin id \"$OLD_PLUGIN_ID\")"
    if [[ -L $OLD_PLUGIN_DIR ]]; then
      run rm -f "$OLD_PLUGIN_DIR"
    else
      run rm -rf "$OLD_PLUGIN_DIR"
    fi
    ((DRY)) || ok "removed $OLD_PLUGIN_DIR; the plugin now lives in $PLUGIN_DIR"
    ;;
  keep)
    warn "$OLD_PLUGIN_DIR is this checkout or the install dir, so it was kept; move it to $PLUGINS_ROOT/$PLUGIN_ID to match the plugin id"
    ;;
esac

# ------------------------------------------------------------------ done
step "Next steps"
say "  1. imp init            create any missing starter files (never overwrites); edit them to personalize"
say "  2. imp doctor          check Ollama, the model, tools and the service"
say "  3. Click the imp for its menu (new line, copy, like, mute 1h, tell me more); hover for the last few lines"
say "  Keep it fresh: see REFRESH.md (imp refresh-prompt)"
