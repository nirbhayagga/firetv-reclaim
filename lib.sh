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
app_field() { awk -v n="$1" -v f="$2" '{ sub(/#.*/, "") } $1 == n { print $f; exit }' "$ROOT/apps.conf"; }
app_target() { local t; t=$(app_field "$1" 2); echo "${t:-$1}"; } # unknown names pass through
app_package() { local t; t=$(app_target "$1"); echo "${t%%/*}"; }

a() { "$ADB" -s "$TV" "$@"; }
run() { a shell "$@" | tr -d '\r'; }
free_mb() { a shell df /data | tr -d '\r' | awk 'END { print int($4 / 1024) }'; }
keep() { [[ " $KEEP " == *" $1 "* ]]; }
installed() { a shell pm path "$1" 2>/dev/null | grep -q package:; }

SAVED="$DATA/backup/$IP/apks" # APKs of the apps REMOVE uninstalled, to put them back
APPS_LIST=/data/local/tmp/firetv-reclaim.apps       # APPS and REMOVE as last applied, to tell
REMOVE_LIST=/data/local/tmp/firetv-reclaim.removed  # which apps were taken out of them

# Copies an app's APK files (base and splits) into the backup before it's uninstalled.
save_apks() {
  local dir="$SAVED/$1" path
  [[ -n "$(ls "$dir"/*.apk 2>/dev/null)" ]] && return 0
  mkdir -p "$dir"
  for path in $(run pm path "$1" | sed 's/^package://'); do
    a pull "$path" "$dir/" >/dev/null 2>&1 || { rm -rf "$dir"; return 1; }
  done
}

# Downloads and installs apps.conf apps by name, then records APPS on the device.
install_apps() { # <name>...
  local list apks apk need
  # shellcheck disable=SC2068 # names are words
  list=$(python3 -I "$ROOT/fetch_apks.py" "$DATA/apks" "$(run getprop ro.product.cpu.abi)" $@) || return 1
  mapfile -t apks <<< "$list"
  need=$(( $(du -cm "${apks[@]}" | tail -1 | cut -f1) * 3 ))  # APK, its unpacked copy, headroom
  (( need <= $(free_mb) )) || { echo "Need about $need MB free to install $*, the device has $(free_mb) MB"; return 1; }
  for apk in "${apks[@]}"; do
    # An app installed from the Appstore has a different signature, so it can't be replaced; keep going.
    printf '%s: %s\n' "$(basename "$apk")" "$(a install -r "$apk" 2>&1 | tail -1)"
  done
  local name perm
  for name in "$@"; do  # apps.conf's optional fourth column
    for perm in $(app_field "$name" 4 | tr , ' '); do
      run pm grant "$(app_package "$name")" "android.permission.$perm" >/dev/null 2>&1 ||
        echo "$name: couldn't grant $perm"
    done
  done
}

# Fire OS accepts one ADB client at a time; release the device on exit, unless the caller holds it.
connect() {
  [[ "$(a get-state 2>/dev/null)" == device ]] && return
  "$ADB" connect "$TV" >/dev/null 2>&1 || true
  trap '"$ADB" disconnect "$TV" >/dev/null 2>&1' EXIT
}
