# Shared by the scripts: device address, adb, settings and the app catalog.
# Usage: . lib.sh <device-ip>[:port]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADB="${ADB:-$ROOT/tools/platform-tools/adb}"
DATA="${DATA:-$ROOT}"             # backup/, logs/, apks/
CONFIG_DIR="${CONFIG_DIR:-$ROOT}" # firetv.conf, firetv-<ip>.conf, presets/
MEDIA="${MEDIA:-$ROOT/media}"

TV="$1"
[[ "$TV" == *:* ]] || TV="$TV:5555"
IP="${TV%%:*}"

# Settings: firetv.conf, then the device's firetv-<ip>.conf. A PRESET from either is applied on top,
# and the device file is read again so its own lines still win.
load_settings() {
  local f
  for f in "$ROOT/firetv.conf" "$CONFIG_DIR/firetv.conf" "$CONFIG_DIR/firetv-$IP.conf"; do
    # shellcheck source=firetv.conf
    if [[ -f "$f" ]]; then . "$f"; fi
  done
}
load_settings
if [[ -n "${PRESET:-}" ]]; then
  for f in "$CONFIG_DIR/presets/$PRESET.conf" "$ROOT/presets/$PRESET.conf" ""; do
    [[ -z "$f" ]] && { echo "No preset named $PRESET (see presets/)" >&2; exit 1; }
    [[ -f "$f" ]] && { . "$f"; break; }
  done
  if [[ -f "$CONFIG_DIR/firetv-$IP.conf" ]]; then . "$CONFIG_DIR/firetv-$IP.conf"; fi
fi

# apps.conf lookups: the package (or package/activity) and the source of an app name.
app_field() { awk -v n="$1" -v f="$2" '$1 == n { print $f; exit }' "$ROOT/apps.conf"; }
app_target() { local t; t=$(app_field "$1" 2); echo "${t:-$1}"; } # unknown names pass through
app_package() { local t; t=$(app_target "$1"); echo "${t%%/*}"; }

a() { "$ADB" -s "$TV" "$@"; }
run() { a shell "$@" | tr -d '\r'; }
free_mb() { a shell df /data | tr -d '\r' | awk 'END { print int($4 / 1024) }'; }
keep() { [[ " $KEEP " == *" $1 "* ]]; }
installed() { a shell pm path "$1" 2>/dev/null | grep -q package:; }

# Fire OS accepts one ADB client at a time; release the device on exit, unless the caller holds it.
connect() {
  [[ "$(a get-state 2>/dev/null)" == device ]] && return
  "$ADB" connect "$TV" >/dev/null 2>&1 || true
  trap '"$ADB" disconnect "$TV" >/dev/null 2>&1' EXIT
}
