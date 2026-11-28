#!/usr/bin/env bash
# omarchy-imp uninstaller. Removes the service, plugin, CLI and widget entry.
# Keeps your config and cache unless --purge-config (or y at the prompt).
# Usage: ./uninstall.sh [--purge-config] [--yes] [--dry-run]
set -euo pipefail

CONFIG_DIR=${IMP_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-imp}
CACHE_DIR=${IMP_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-imp}
PLUGIN_DIR=${IMP_PLUGIN_DIR:-$HOME/.config/omarchy/plugins/imp}
UNIT_DIR=${IMP_UNIT_DIR:-$HOME/.config/systemd/user}
BIN_DIR=${IMP_BIN_DIR:-$HOME/.local/bin}
SHELL_JSON=$HOME/.config/omarchy/shell.json

PURGE=0 YES=0 DRY=0
while (($#)); do
  case $1 in
    --purge-config) PURGE=1 ;;
    --yes|-y) YES=1 ;;
    --dry-run|-n) DRY=1 ;;
    -h|--help)
      echo "usage: $0 [--purge-config] [--yes] [--dry-run]"
      echo "  --purge-config  also delete $CONFIG_DIR and $CACHE_DIR"
      exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*" >&2; }
run() {
  if ((DRY)); then
    printf '  [dry-run]'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

((DRY)) && echo "Dry run: nothing will be changed."

# service
if command -v systemctl >/dev/null; then
  if systemctl --user cat imp.service >/dev/null 2>&1; then
    run systemctl --user disable --now imp.service || warn "could not stop/disable imp.service"
    ok "stopped and disabled imp.service"
  fi
fi
if [[ -f $UNIT_DIR/imp.service ]]; then
  run rm -f "$UNIT_DIR/imp.service"
  command -v systemctl >/dev/null && { run systemctl --user daemon-reload || true; }
  ok "removed $UNIT_DIR/imp.service"
fi

# plugin: only if it really is ours
if [[ -d $PLUGIN_DIR ]]; then
  if [[ -f $PLUGIN_DIR/imp.py ]] && grep -q '"id": "imp"' "$PLUGIN_DIR/manifest.json" 2>/dev/null; then
    run rm -rf "$PLUGIN_DIR"
    ok "removed $PLUGIN_DIR"
  else
    warn "$PLUGIN_DIR doesn't look like the imp plugin; left alone"
  fi
fi

# CLI: only if it's ours
if [[ -e $BIN_DIR/imp || -L $BIN_DIR/imp ]]; then
  if [[ -L $BIN_DIR/imp ]] || grep -q 'omarchy-imp' "$BIN_DIR/imp" 2>/dev/null; then
    run rm -f "$BIN_DIR/imp"
    ok "removed $BIN_DIR/imp"
  else
    warn "$BIN_DIR/imp isn't the omarchy-imp CLI; left alone"
  fi
fi

# widget entry in shell.json, only if present
if [[ -f $SHELL_JSON ]]; then
  python3 - "$SHELL_JSON" "$DRY" <<'PY' || warn "could not update $SHELL_JSON; remove the imp widget from the bar yourself"
import json, os, shutil, sys, time
path, dry = sys.argv[1], sys.argv[2] == "1"
data = json.load(open(path))
layout = (data.get("bar") or {}).get("layout") or {}
def is_imp(e):
    return e == "imp" or (isinstance(e, dict) and e.get("id") == "imp")
hits = [k for k, sec in layout.items() if isinstance(sec, list) and any(is_imp(e) for e in sec)]
if not hits:
    sys.exit(0)
if dry:
    print(f"  [dry-run] would back up {path} and remove the imp widget from bar.layout.{', '.join(hits)}")
    sys.exit(0)
backup = f"{path}.bak.{time.strftime('%Y%m%d-%H%M%S')}"
shutil.copy2(path, backup)
for k in hits:
    layout[k] = [e for e in layout[k] if not is_imp(e)]
tmp = path + ".imp-tmp"
with open(tmp, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
print(f"  ok    removed the widget from the bar layout (backup: {backup})")
PY
fi

# config and cache
purge=$PURGE
if ((!purge)) && ((!YES)) && [[ -t 0 && -d $CONFIG_DIR ]]; then
  read -r -p "Also delete your config ($CONFIG_DIR) and cache ($CACHE_DIR)? [y/N] " reply || reply=""
  [[ $reply == [yY]* ]] && purge=1
fi
if ((purge)); then
  for d in "$CONFIG_DIR" "$CACHE_DIR"; do
    if [[ -d $d ]]; then
      run rm -rf "$d"
      ok "deleted $d"
    fi
  done
else
  echo "Kept your config ($CONFIG_DIR) and cache ($CACHE_DIR). Delete them with --purge-config."
fi
echo "Done. If the bar still shows the widget, reload the shell: omarchy restart shell"
