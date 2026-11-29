#!/usr/bin/env bash
# omarchy-imp installer. User-level only, idempotent, never uses sudo.
# Usage: ./install.sh [--add-widget] [--no-service] [--model NAME] [--pull] [--yes] [--dry-run]
set -euo pipefail

REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONFIG_DIR=${IMP_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-imp}
PLUGIN_DIR=${IMP_PLUGIN_DIR:-$HOME/.config/omarchy/plugins/imp}
UNIT_DIR=${IMP_UNIT_DIR:-$HOME/.config/systemd/user}
BIN_DIR=${IMP_BIN_DIR:-$HOME/.local/bin}
OMARCHY_DIR=$HOME/.config/omarchy
SHELL_JSON=$OMARCHY_DIR/shell.json
OLLAMA_URL=${IMP_OLLAMA:-http://127.0.0.1:11434}
DEFAULT_MODEL=gemma3:12b

ADD_WIDGET=0 NO_SERVICE=0 YES=0 DRY=0 PULL=0 MODEL_ARG=""

usage() {
  cat <<EOF
Install omarchy-imp for the current user.

  --add-widget   add {"id":"imp"} to the start of bar.layout.right in shell.json (backup first)
  --no-service   don't enable/start imp.service
  --model NAME   model for a newly created config.toml (default $DEFAULT_MODEL)
  --pull         run 'ollama pull' for a missing model without asking
  --yes          don't ask questions (never pulls unless --pull is also given)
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
    --dry-run|-n) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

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
  warn "/usr/bin/python3 not found; the service unit uses it. Edit ExecStart in $UNIT_DIR/imp.service."
fi
if [[ -d $OMARCHY_DIR ]]; then
  ok "Omarchy config found"
else
  warn "$OMARCHY_DIR not found; this doesn't look like Omarchy. The service will run, but the bar widget needs Omarchy's shell."
fi

# Conflicting older installs: warn, never touch.
if command -v systemctl >/dev/null && systemctl --user is-active --quiet imp-familiar.service 2>/dev/null; then
  warn "an older familiar service (imp-familiar.service) is running. Two instances would fight over the GPU and duplicate lines."
  warn "Stop it yourself if this replaces it: systemctl --user disable --now imp-familiar.service"
fi
for old in "$(dirname "$PLUGIN_DIR")"/*imp*; do
  [[ -d $old && $old != "$PLUGIN_DIR" ]] || continue
  warn "An older familiar plugin exists at $old; remove it from the bar to avoid two widgets."
done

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
step "Installing the plugin to $PLUGIN_DIR"
run mkdir -p "$PLUGIN_DIR"
for f in manifest.json BarWidget.qml imp.py; do
  run install -m644 "$REPO_DIR/plugin/$f" "$PLUGIN_DIR/$f"
done
ok "plugin files copied"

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
# Reference templates: always refreshed (the service ignores *.example.md).
run install -m644 "$REPO_DIR/config/config.example.toml" "$REPO_DIR/config/about.example.md" \
  "$REPO_DIR/config/refresh-prompt.md" "$CONFIG_DIR/"
run install -m644 "$REPO_DIR"/config/context/*.example.md "$CONFIG_DIR/context/"
ok "templates refreshed (*.example.md, refresh-prompt.md)"

# ------------------------------------------------------------------ CLI
step "Installing the imp command to $BIN_DIR"
run install -Dm755 "$REPO_DIR/bin/imp" "$BIN_DIR/imp"
ok "$BIN_DIR/imp"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not on your PATH; add it or call $BIN_DIR/imp" ;;
esac

# ------------------------------------------------------------------ service
step "Installing imp.service to $UNIT_DIR"
case $PLUGIN_DIR in
  *[[:space:]]*) warn "plugin path contains spaces; systemd's ExecStart may need quoting" ;;
esac
unit=$(<"$REPO_DIR/systemd/imp.service")
unit=${unit//@PLUGIN_DIR@/$PLUGIN_DIR}
env_lines=""
[[ -n ${IMP_CONFIG_DIR:-} ]] && env_lines+="Environment=IMP_CONFIG_DIR=$CONFIG_DIR"$'\n'
[[ -n ${IMP_CACHE_DIR:-} ]] && env_lines+="Environment=IMP_CACHE_DIR=$IMP_CACHE_DIR"$'\n'
[[ -n ${IMP_OLLAMA:-} ]] && env_lines+="Environment=IMP_OLLAMA=$IMP_OLLAMA"$'\n'
if [[ -n $env_lines ]]; then
  unit=${unit/\[Service\]$'\n'/[Service]$'\n'$env_lines}
fi
if ((DRY)); then
  say "  [dry-run] would write $UNIT_DIR/imp.service with ExecStart=/usr/bin/python3 -I $PLUGIN_DIR/imp.py"
else
  mkdir -p "$UNIT_DIR"
  printf '%s\n' "$unit" >"$UNIT_DIR/imp.service"
  ok "$UNIT_DIR/imp.service"
fi

if ! command -v systemctl >/dev/null; then
  warn "systemctl not found; start the service yourself: /usr/bin/python3 -I $PLUGIN_DIR/imp.py"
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
  say "  Add the widget in the bar settings, or put {\"id\": \"imp\"} into bar.layout.right in"
  say "  $SHELL_JSON. If it doesn't appear, reload the shell: omarchy restart shell"
}
if ((ADD_WIDGET)); then
  if [[ ! -f $SHELL_JSON ]]; then
    warn "$SHELL_JSON not found"; widget_manual
  else
    rc=0
    python3 - "$SHELL_JSON" "$DRY" <<'PY' || rc=$?
import json, os, shutil, sys, time
path, dry = sys.argv[1], sys.argv[2] == "1"
try:
    data = json.load(open(path))
    layout = data["bar"]["layout"]
    right = layout["right"]
    assert isinstance(right, list)
except Exception:
    sys.exit(3)
def is_imp(e):
    return e == "imp" or (isinstance(e, dict) and e.get("id") == "imp")
if any(is_imp(e) for sec in layout.values() if isinstance(sec, list) for e in sec):
    print("  ok    widget already in the bar layout")
    sys.exit(0)
if dry:
    print(f'  [dry-run] would back up {path} and add {{"id": "imp"}} to bar.layout.right')
    sys.exit(0)
backup = f"{path}.bak.{time.strftime('%Y%m%d-%H%M%S')}"
shutil.copy2(path, backup)
right.insert(0, {"id": "imp"})
tmp = path + ".imp-tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
print(f"  ok    added the widget to bar.layout.right (backup: {backup})")
PY
    if ((rc != 0)); then
      warn "shell.json doesn't have the expected bar.layout.right list; not touched"
      widget_manual
    fi
  fi
else
  widget_manual
  say "  (or re-run with --add-widget)"
fi

# ------------------------------------------------------------------ done
step "Next steps"
say "  1. imp init            create about.md and context/*.md, then edit their placeholders"
say "  2. imp doctor          check Ollama, the model, tools and the service"
say "  3. Click the imp for its menu (new line, copy, like, mute 1h, tell me more); hover for the last few lines"
say "  Keep it fresh: see REFRESH.md (imp refresh-prompt)"
