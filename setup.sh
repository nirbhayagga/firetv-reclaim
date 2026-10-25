#!/usr/bin/env bash
# Full setup for a Fire TV device (TV or stick): backup, debloat, apps, reboot, home/button redirect.
# Usage: ./setup.sh <device-ip>[:port] [--no-reboot]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ADB="$ROOT/tools/platform-tools/adb"
TV="${1:?usage: $0 <tv-ip>[:port] [--no-reboot]}"
[[ "$TV" == *:* ]] || TV="$TV:5555"
IP="${TV%%:*}"
REBOOT=1
[[ "${2:-}" == "--no-reboot" ]] && REBOOT=0
a() { "$ADB" -s "$TV" "$@"; }
step() { printf '\n== %s\n' "$*"; }

if [[ ! -x "$ADB" ]]; then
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
  echo "TV not reachable/authorized at $TV"; exit 1
}

step "Connecting to $TV (accept 'Allow USB debugging' on the TV and tick 'Always allow')"
"$ADB" connect "$TV" >/dev/null 2>&1 || true
# Fire OS accepts one ADB client at a time; release the device for the watchdog when done.
trap '"$ADB" disconnect "$TV" >/dev/null 2>&1' EXIT
wait_for_device
MODEL=$(a shell getprop ro.product.model | tr -d '\r')
OS=$(a shell getprop ro.build.version.name | tr -d '\r')
ABI=$(a shell getprop ro.product.cpu.abi | tr -d '\r')
echo "$MODEL, $OS, $ABI"
[[ "$MODEL" == AFTKMST12 ]] || echo "Note: package lists were made on an AFTKMST12; missing packages are just skipped."

BK="$ROOT/backup/$IP"
if [[ ! -d "$BK" ]]; then
  step "Backing up packages and settings to backup/$IP"
  mkdir -p "$BK"
  a shell getprop > "$BK/getprop.txt"
  a shell pm list packages -f -u > "$BK/packages_all.txt"
  a shell pm list packages -d > "$BK/packages_disabled.txt"
  a shell pm list packages -3 > "$BK/packages_3rdparty.txt"
  for ns in system secure global; do a shell settings list "$ns" > "$BK/settings_$ns.txt"; done
fi

step "Debloating"
"$ROOT/firetv-debloat.sh" apply "$TV"

step "Installing apps"
python3 -I "$ROOT/fetch_apks.py" "$ROOT/apks" "$ABI" | while read -r apk; do
  printf '%s: ' "$(basename "$apk")"
  a install -r "$apk" | tail -1
done

if (( REBOOT )); then
  step "Rebooting so the disabled apps stop running"
  a reboot
  sleep 20
  for i in $(seq 1 40); do
    "$ADB" connect "$TV" >/dev/null 2>&1 || true
    [[ "$(a shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]] && break
    sleep 4
  done
  sleep 10
fi

step "Starting the home screen / remote button redirect"
RULES="$ROOT/homeredirect/rules.conf"
[[ -f "$ROOT/homeredirect/rules-$IP.conf" ]] && RULES="$ROOT/homeredirect/rules-$IP.conf"
"$ROOT/homeredirect/homeredirect.sh" "$TV" deploy "$RULES"

cat <<EOF

Done. On the TV:
  - Open Projectivy once and finish its setup (allow TV listings; notification access is optional).
  - Settings > Preferences > Featured Content: turn video/audio autoplay off.
The redirect stops if the TV loses power; the homelab watchdog (watchdog/) restarts it.
EOF
