# shellcheck shell=bash
# Shared by the scripts: device address, adb, settings and the app catalog.
# Usage: . lib.sh <device-ip>[:port]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# adb from tools/ (setup.sh downloads it there), else the one on the PATH.
if [[ -z "${ADB:-}" ]]; then
  ADB="$ROOT/tools/platform-tools/adb"
  [[ -x "$ADB" ]] || ADB="$(command -v adb || echo "$ADB")"
fi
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

# apps.conf lookups: the package (or package/activity), the source and the key=value options of an app name.
app_field() { awk -v n="$1" -v f="$2" '{ sub(/#.*/, "") } $1 == n { print $f; exit }' "$ROOT/apps.conf"; }
app_option() { # <name> <key>, e.g. grant or sdk
  awk -v n="$1" -v k="$2=" '{ sub(/#.*/, "") } $1 == n { for (i = 4; i <= NF; i++) if (index($i, k) == 1) print substr($i, length(k) + 1); exit }' "$ROOT/apps.conf"
}
app_target() { local t; t=$(app_field "$1" 2); echo "${t:-$1}"; } # unknown names pass through
app_package() { local t; t=$(app_target "$1"); echo "${t%%/*}"; }

a() { "$ADB" -s "$TV" "$@"; }
run() { a shell "$@" | tr -d '\r'; }
free_mb() { a shell df /data | tr -d '\r' | awk 'END { print int($4 / 1024) }'; }
keep() { [[ " $KEEP " == *" $1 "* ]]; }
# Not a pipe into grep -q: that can end adb with SIGPIPE, which pipefail turns into "not installed".
installed() { [[ "$(a shell pm path "$1" 2>/dev/null)" == *package:* ]]; }

SAVED="$DATA/backup/$IP/apks" # APKs of the apps REMOVE uninstalled, to put them back
APPS_LIST=/data/local/tmp/firetv-reclaim.apps       # APPS and REMOVE as last applied, to tell
REMOVE_LIST=/data/local/tmp/firetv-reclaim.removed  # which apps were taken out of them
INSTALLED_LIST=/data/local/tmp/firetv-reclaim.installed  # "<name> <sha256>" of each APK installed from here

# Copies an app's APK files (base and splits) into the backup before it's uninstalled.
save_apks() {
  local dir="$SAVED/$1" path
  [[ -n "$(ls "$dir"/*.apk 2>/dev/null)" ]] && return 0
  mkdir -p "$dir"
  for path in $(run pm path "$1" | sed 's/^package://'); do
    a pull "$path" "$dir/" >/dev/null 2>&1 || { rm -rf "$dir"; return 1; }
  done
}

# Downloads and installs apps.conf apps by name, then grants the permissions in their grant= option.
# Apps whose sdk= option is above the device's Android version are skipped with a note. With -changed,
# only APKs that differ from what this installed before go on (an update).
install_apps() { # [-changed] <name>...
  local changed=0 sdk min names=() name list apks apk sha need out
  [[ "${1:-}" == -changed ]] && { changed=1; shift; }
  sdk=$(run getprop ro.build.version.sdk)
  for name in "$@"; do
    min=$(app_option "$name" sdk)
    if (( ${min:-0} > ${sdk:-0} )); then echo "$name: needs Android API $min, the device has ${sdk:-?}"; continue; fi
    names+=("$name")
  done
  (( ${#names[@]} )) || return 0
  list=$(fetch_apps "$(run getprop ro.product.cpu.abi)" "${names[@]}") || return 1
  mapfile -t apks <<< "$list"
  if (( changed )); then
    local have i keep_names=() keep_apks=()
    have=$(run "cat $INSTALLED_LIST 2>/dev/null; true")
    for i in "${!names[@]}"; do
      sha=$(sha256sum "${apks[$i]}" | cut -c1-64)
      if [[ $'\n'"$have"$'\n' == *$'\n'"${names[$i]} $sha"$'\n'* ]]; then continue; fi
      keep_names+=("${names[$i]}"); keep_apks+=("${apks[$i]}")
    done
    names=("${keep_names[@]}"); apks=("${keep_apks[@]}")
    (( ${#names[@]} )) || { echo "all up to date"; return 0; }
  fi
  need=$(( $(du -cm "${apks[@]}" | tail -1 | cut -f1) * 3 ))  # APK, its unpacked copy, headroom
  (( need <= $(free_mb) )) || { echo "Need about $need MB free to install ${names[*]}, the device has $(free_mb) MB"; return 1; }
  local i perm
  for i in "${!names[@]}"; do
    name=${names[$i]}; apk=${apks[$i]}
    # An app installed from the Appstore has a different signature, so it can't be replaced; keep going.
    out=$(a install -r "$apk" 2>&1 | tail -1) || true
    printf '%s: %s\n' "$(basename "$apk")" "$out"
    [[ "$out" == Success* ]] || continue
    sha=$(sha256sum "$apk" | cut -c1-64)
    run "grep -v '^$name ' $INSTALLED_LIST > $INSTALLED_LIST.new 2>/dev/null; echo '$name $sha' >> $INSTALLED_LIST.new; mv $INSTALLED_LIST.new $INSTALLED_LIST"
    for perm in $(app_option "$name" grant | tr , ' '); do
      run pm grant "$(app_package "$name")" "android.permission.$perm" >/dev/null 2>&1 ||
        echo "$name: couldn't grant $perm"
    done
  done
}

# Downloads apps.conf apps and prints their verified APK paths. One download at a time per apks/ folder,
# so a watchdog looking after several devices doesn't fetch the same file twice at once.
fetch_apps() { # <abi> <name>...
  local abi="$1"; shift
  mkdir -p "$DATA/apks"
  if command -v flock >/dev/null; then
    # BusyBox's flock (the Docker image) takes no -w, so the plain form.
    flock "$DATA/apks/.lock" python3 -I "$ROOT/fetch_apks.py" "$DATA/apks" "$abi" "$@"
  else
    python3 -I "$ROOT/fetch_apks.py" "$DATA/apks" "$abi" "$@"
  fi
}

# Fire OS accepts one ADB client at a time; release the device on exit, unless the caller holds it.
connect() {
  [[ "$(a get-state 2>/dev/null)" == device ]] && return
  "$ADB" connect "$TV" >/dev/null 2>&1 || true
  trap '"$ADB" disconnect "$TV" >/dev/null 2>&1' EXIT
}
