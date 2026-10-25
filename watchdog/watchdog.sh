#!/bin/sh
# Keeps HomeRedirect running on each device in $DEVICES (space-separated, ip or ip:port): starts it
# after a reboot or power cut, pushes changed rules (picked up live) or a new dex (helper restarted).
# Rules per device: $RULES_DIR/rules-<ip>.conf, else $RULES_DIR/rules.conf, else the image default.
set -u
APP="${APP:-/app}"
RULES_DIR="${RULES_DIR:-/rules}"
INTERVAL="${INTERVAL:-60}"
RETRY_REFUSED="${RETRY_REFUSED:-3600}"
DIR=/data/local/tmp
STATE=/tmp/firetv-watchdog
mkdir -p "$STATE"

log() { echo "$(date '+%F %T') $*"; }
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
remote_md5() { adb -s "$1" shell md5sum "$2" 2>/dev/null | cut -d' ' -f1; }
running() { adb -s "$1" shell pidof homeredirect >/dev/null 2>&1; }

rules_for() {
  for f in "$RULES_DIR/rules-$1.conf" "$RULES_DIR/rules.conf" "$APP/rules.conf"; do
    [ -f "$f" ] && { echo "$f"; return; }
  done
}

check() { # <ip> <ip:port>
  ip="$1"; dev="$2"
  timeout 5 adb connect "$dev" >/dev/null 2>&1
  [ "$(adb -s "$dev" get-state 2>/dev/null)" = device ] || return

  rules=$(rules_for "$ip")
  if [ "$(md5 "$rules")" != "$(remote_md5 "$dev" "$DIR/homeredirect.conf")" ]; then
    adb -s "$dev" push "$rules" "$DIR/homeredirect.conf" >/dev/null 2>&1 && log "$ip: pushed $rules"
  fi
  if [ "$(md5 "$APP/homeredirect.dex")" != "$(remote_md5 "$dev" "$DIR/homeredirect.dex")" ]; then
    adb -s "$dev" push "$APP/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null 2>&1 && log "$ip: pushed new dex"
    adb -s "$dev" shell 'pid=$(pidof homeredirect) && kill $pid' >/dev/null 2>&1
    rm -f "$STATE/$ip.refused"
    sleep 1
  fi
  running "$dev" && return

  # A device whose framework doesn't match (e.g. a newer Fire OS) makes the helper exit; retry rarely.
  if [ -f "$STATE/$ip.refused" ] && [ $(( $(date +%s) - $(cat "$STATE/$ip.refused") )) -lt "$RETRY_REFUSED" ]; then
    return
  fi
  adb -s "$dev" shell "CLASSPATH=$DIR/homeredirect.dex nohup app_process /system/bin --nice-name=homeredirect \
    HomeRedirect $DIR/homeredirect.conf > $DIR/homeredirect.log 2>&1 &"
  sleep 3
  if running "$dev"; then
    rm -f "$STATE/$ip.refused"
    log "$ip: started helper"
  else
    date +%s > "$STATE/$ip.refused"
    log "$ip: helper exited, retrying in ${RETRY_REFUSED}s: $(adb -s "$dev" shell tail -1 $DIR/homeredirect.log 2>/dev/null)"
  fi
}

# As PID 1 in a container, exit on docker stop instead of waiting to be killed.
trap 'adb kill-server >/dev/null 2>&1; exit 0' TERM INT
adb start-server >/dev/null 2>&1
log "watching: ${DEVICES:?set DEVICES to the Fire TV IPs}"
while true; do
  for d in $DEVICES; do
    case "$d" in *:*) ip="${d%%:*}"; dev="$d" ;; *) ip="$d"; dev="$d:5555" ;; esac
    check "$ip" "$dev"
    # Fire OS accepts one ADB client at a time; let go so a desktop can connect between checks.
    adb disconnect "$dev" >/dev/null 2>&1
  done
  sleep "$INTERVAL" &
  wait $!
done
