#!/usr/bin/env bash
# omarchy-imp uninstaller. Removes the service, plugin, CLI and widget entry.
# Keeps your config and cache unless --purge-config (or y at the prompt).
# Usage: ./uninstall.sh [--purge-config] [--yes] [--dry-run]
set -euo pipefail

CONFIG_DIR=${IMP_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/omarchy-imp}
CACHE_DIR=${IMP_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-imp}
PLUGIN_ID=io.github.ssarayev.imp
OLD_PLUGIN_ID=imp   # plugin id used before the marketplace layout
PLUGINS_ROOT=$HOME/.config/omarchy/plugins
PLUGIN_DIR=${IMP_PLUGIN_DIR:-$PLUGINS_ROOT/$PLUGIN_ID}
OLD_PLUGIN_DIR=$PLUGINS_ROOT/$OLD_PLUGIN_ID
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

# is_imp_file PATH: PATH is (or links to) a launcher or unit that omarchy-imp installed:
# it carries the "Managed by omarchy-imp" marker, or the first lines every older
# launcher ("""imp: control omarchy-imp, ...) or unit (# omarchy-imp service. ...) had.
is_imp_file() {
  local top
  [[ -f $1 ]] && top=$(head -n 5 -- "$1" 2>/dev/null) &&
    grep -qE '^# Managed by omarchy-imp|^"""imp: control omarchy-imp, |^# omarchy-imp service\. ' <<<"$top"
}

# service: stopped and removed only if the unit file is Imp's
UNIT_FILE=$UNIT_DIR/imp.service
if is_imp_file "$UNIT_FILE"; then
  if command -v systemctl >/dev/null; then
    run systemctl --user disable --now imp.service || warn "could not stop/disable imp.service"
    ok "stopped and disabled imp.service"
  fi
  run rm -f "$UNIT_FILE"
  command -v systemctl >/dev/null && { run systemctl --user daemon-reload || true; }
  ok "removed $UNIT_FILE"
elif [[ -e $UNIT_FILE || -L $UNIT_FILE ]]; then
  warn "$UNIT_FILE wasn't installed by omarchy-imp; left it and its service alone"
fi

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

# remove_plugin DIR ID...: delete DIR only if it really is ours.
remove_plugin() {
  local dir=$1; shift
  [[ -e $dir || -L $dir ]] || return 0
  if is_our_plugin "$dir" "$@"; then
    if [[ -L $dir ]]; then run rm -f "$dir"; else run rm -rf "$dir"; fi
    ok "removed $dir"
  else
    warn "$dir doesn't look like the imp plugin; left alone"
    return 1
  fi
}

# plugin: the current dir (a copy or an `omarchy plugin add` checkout), plus any
# leftover install under the old plugin id, so no second widget is left behind.
remove_plugin "$PLUGIN_DIR" "$PLUGIN_ID" "$OLD_PLUGIN_ID" || true
OLD_OURS=1
if [[ $OLD_PLUGIN_DIR != "$PLUGIN_DIR" ]]; then
  remove_plugin "$OLD_PLUGIN_DIR" "$OLD_PLUGIN_ID" "$PLUGIN_ID" || OLD_OURS=0
fi

# CLI: only if it's ours
if is_imp_file "$BIN_DIR/imp"; then
  run rm -f "$BIN_DIR/imp"
  ok "removed $BIN_DIR/imp"
elif [[ -e $BIN_DIR/imp || -L $BIN_DIR/imp ]]; then
  warn "$BIN_DIR/imp isn't the omarchy-imp CLI; left alone"
fi

# widget entry in shell.json, only if present
if [[ -f $SHELL_JSON ]]; then
  # The old "imp" entry is only removed if the old plugin dir was ours or is gone.
  python3 -I - "$SHELL_JSON" "$DRY" "$PLUGIN_ID" "$OLD_PLUGIN_ID" "$OLD_OURS" <<'PY' || warn "could not update $SHELL_JSON; remove the imp widget from the bar yourself"
import json, os, shutil, sys, time
path, dry, new, old, old_ours = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], sys.argv[5] == "1"
ids = {new, old} if old_ours else {new}
data = json.load(open(path))
layout = (data.get("bar") or {}).get("layout") or {}
def is_imp(e):
    return (e if isinstance(e, str) else e.get("id") if isinstance(e, dict) else None) in ids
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
