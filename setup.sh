#!/usr/bin/env bash
# Full setup for a Fire TV device (TV or stick): backup, debloat, apps, reboot, home/button redirect,
# screensaver and your media. Settings are in firetv.conf. The Docker watchdog runs this for new devices.
# Usage: ./setup.sh <device-ip>[:port] [--no-reboot]
set -euo pipefail
. "$(dirname "$0")/lib.sh" "${1:?usage: $0 <device-ip>[:port] [--no-reboot]}"
REBOOT=1
[[ "${2:-}" == "--no-reboot" ]] && REBOOT=0
MARKER=/data/local/tmp/firetv-reclaim.setup
step() { printf '\n== %s\n' "$*"; }

# Opens each missing Appstore app's page and waits for it to be installed (you press Get).
appstore() {
  local name pkg i
  for name in $APPSTORE; do
    pkg=$(app_package "$name")
    if installed "$pkg"; then echo "$name: already installed"; continue; fi
    echo "$name: press Get on the screen (waiting up to ${APPSTORE_WAIT_SEC}s)"
    run "input keyevent WAKEUP; am start -a android.intent.action.VIEW -d 'amzn://apps/android?p=$pkg'" >/dev/null
    for ((i = 0; i < APPSTORE_WAIT_SEC; i += 5)); do installed "$pkg" && break; sleep 5; done
    if installed "$pkg"; then echo "$name: installed"; else echo "$name: not installed, skipped"; fi
  done
  run input keyevent HOME >/dev/null
}

if [[ ! -x "$ADB" ]]; then  # lib.sh found neither tools/platform-tools/adb nor adb on the PATH
  step "Downloading adb (Google platform-tools)"
  mkdir -p "$ROOT/tools"
  curl -fsSL -o "$ROOT/tools/platform-tools.zip" https://dl.google.com/android/repository/platform-tools-latest-linux.zip
  unzip -q -o "$ROOT/tools/platform-tools.zip" -d "$ROOT/tools" && rm "$ROOT/tools/platform-tools.zip"
fi

wait_for_device() {
  for i in $(seq 1 60); do
    [[ "$(a get-state 2>/dev/null)" == device ]] && return 0
    (( i % 10 == 0 )) && { "$ADB" disconnect "$TV" >/dev/null 2>&1; "$ADB" connect "$TV" >/dev/null 2>&1; }
    sleep 3
  done
  echo "Device not reachable/authorized at $TV"; exit 1
}

step "Connecting to $TV (accept 'Allow USB debugging' on the screen and tick 'Always allow')"
connect
wait_for_device
MODEL=$(run getprop ro.product.model)
OS=$(run getprop ro.build.version.name)
ABI=$(run getprop ro.product.cpu.abi)
echo "$MODEL, $OS, $ABI, $(free_mb) MB free"
[[ "$MODEL" == AFTKMST12 ]] || echo "Note: package lists were made on an AFTKMST12; missing packages are just skipped."

BK="$DATA/backup/$IP"
if [[ ! -d "$BK" ]]; then
  step "Backing up packages and settings to $BK"
  mkdir -p "$BK"
  a shell getprop > "$BK/getprop.txt"
  a shell pm list packages -f -u > "$BK/packages_all.txt"
  a shell pm list packages -d > "$BK/packages_disabled.txt"
  a shell pm list packages -3 > "$BK/packages_3rdparty.txt"
  for ns in system secure global; do a shell settings list "$ns" > "$BK/settings_$ns.txt"; done
fi

step "Debloating"
"$ROOT/firetv-debloat.sh" "$TV" apply

if [[ -n "$APPS" ]]; then
  step "Installing apps: $APPS"
  # shellcheck disable=SC2086 # APPS is a list
  install_apps $APPS || exit 1
fi
run "echo '$APPS' > $APPS_LIST"

if [[ -n "$APPSTORE" ]]; then
  step "Appstore apps: $APPSTORE"
  appstore
fi

if (( REBOOT )); then
  step "Rebooting so the disabled apps stop running"
  a reboot
  sleep 20
  for i in $(seq 1 40); do
    "$ADB" connect "$TV" >/dev/null 2>&1 || true
    [[ "$(run getprop sys.boot_completed 2>/dev/null)" == 1 ]] && break
    sleep 4
  done
  sleep 10
fi

RULES=$("$ROOT/homeredirect/homeredirect.sh" "$TV" rules)
if [[ -n "$RULES" ]]; then
  step "Starting the home screen / remote button redirect"
  "$ROOT/homeredirect/homeredirect.sh" "$TV" deploy
fi

if [[ " $APPS " == *" aerialviews "* ]]; then
  step "Screensaver"
  "$ROOT/screensaver.sh" "$TV" apply
  [[ -d "$MEDIA" ]] && "$ROOT/screensaver.sh" "$TV" media
fi

run "date '+%F %T' > $MARKER"
echo
echo "Done, $(free_mb) MB free."
[[ " $APPS " == *" projectivy "* ]] &&
  echo "On the device, open Projectivy once and finish its setup (allow TV listings; notification access is optional)."
[[ -n "$HOME_APP" ]] ||
  echo "Amazon's home stays: in Settings > Preferences > Featured Content, turn video and audio autoplay off."
[[ -n "$RULES" ]] &&
  echo "The redirect stops if the device loses power; the homelab watchdog (watchdog/) restarts it."
exit 0
