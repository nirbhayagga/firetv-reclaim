#!/bin/sh
# Looks after each device in $DEVICES (space-separated, ip or ip:port):
# - runs setup.sh once on a device that hasn't been set up (SETUP=0 turns this off)
# - starts HomeRedirect after a reboot or power cut, pushes changed rules (picked up live) or a new
#   dex (helper restarted)
# - copies $MEDIA/all and $MEDIA/<ip> to the screensaver when they change
# - with REMOTE_PORT set, serves a phone keyboard page for typing into the TVs
# Settings and rules come from $CONFIG_DIR (firetv.conf, firetv-<ip>.conf, rules.conf, rules-<ip>.conf)
# on top of the image defaults, the same way setup.sh reads them.
set -u -o pipefail
APP="${APP:-/app}"
export CONFIG_DIR="${CONFIG_DIR:-/config}" MEDIA="${MEDIA:-/media}" DATA="${DATA:-/data}" ADB="${ADB:-adb}"
INTERVAL="${INTERVAL:-60}"
SETUP="${SETUP:-1}"
RETRY_REFUSED="${RETRY_REFUSED:-3600}"
DIR=/data/local/tmp
STATE=/tmp/firetv-watchdog
mkdir -p "$STATE"

log() { echo "$(date '+%F %T') $*"; }
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
remote_md5() { adb -s "$1" shell md5sum "$2" 2>/dev/null | cut -d' ' -f1; }
running() { adb -s "$1" shell pidof homeredirect >/dev/null 2>&1; }
# True if <state file> was written less than RETRY_REFUSED seconds ago.
recent() { [ -f "$1" ] && [ $(( $(date +%s) - $(cat "$1") )) -lt "$RETRY_REFUSED" ]; }

check() { # <ip> <ip:port>
  ip="$1"; dev="$2"
  timeout 5 adb connect "$dev" >/dev/null 2>&1
  state=$(adb -s "$dev" get-state 2>&1)
  case "$state" in
    device) rm -f "$STATE/$ip.unauthorized" ;;
    *unauthorized*)
      [ -f "$STATE/$ip.unauthorized" ] || log "$ip: waiting for 'Allow USB debugging' on the screen (tick 'Always allow')"
      touch "$STATE/$ip.unauthorized"; return ;;
    *) return ;;
  esac

  if [ "$SETUP" = 1 ] && [ "$(adb -s "$dev" shell "[ -f $DIR/firetv-reclaim.setup ] && echo yes" | tr -d '\r')" != yes ]; then
    recent "$STATE/$ip.setupfail" && return
    log "$ip: not set up yet, running setup.sh"
    if "$APP/setup.sh" "$dev" 2>&1 | sed "s/^/$ip: /"; then
      rm -f "$STATE/$ip.setupfail"; log "$ip: setup done"
    else
      date +%s > "$STATE/$ip.setupfail"; log "$ip: setup failed, retrying in ${RETRY_REFUSED}s"
    fi
    return
  fi

  # Media: sync when the files for this device change (and once after the container starts).
  if [ -d "$MEDIA" ]; then
    sum=$(find "$MEDIA/all" "$MEDIA/$ip" -type f -exec stat -c '%s %n' {} + 2>/dev/null | sort | md5sum | cut -c1-32)
    if [ "$sum" != "$(cat "$STATE/$ip.media" 2>/dev/null)" ]; then
      "$APP/screensaver.sh" "$dev" media | while read -r line; do log "$line"; done && echo "$sum" > "$STATE/$ip.media"
    fi
  fi

  # Rules from the settings; none (e.g. the minimal preset) means no helper.
  rules="$STATE/$ip.rules"
  "$APP/homeredirect/homeredirect.sh" "$dev" rules > "$rules" || { log "$ip: can't build rules, check the settings"; return; }
  [ -s "$rules" ] || return
  if [ "$(md5 "$rules")" != "$(remote_md5 "$dev" "$DIR/homeredirect.conf")" ]; then
    adb -s "$dev" push "$rules" "$DIR/homeredirect.conf" >/dev/null 2>&1 && log "$ip: pushed new rules"
  fi
  if [ "$(md5 "$APP/homeredirect/homeredirect.dex")" != "$(remote_md5 "$dev" "$DIR/homeredirect.dex")" ]; then
    adb -s "$dev" push "$APP/homeredirect/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null 2>&1 && log "$ip: pushed new dex"
    adb -s "$dev" shell 'pid=$(pidof homeredirect) && kill $pid
      for p in $(pidof logcat); do grep -q "notify callbacks" /proc/$p/cmdline 2>/dev/null && kill $p; done' >/dev/null 2>&1
    rm -f "$STATE/$ip.refused"
    sleep 1
  fi

  running "$dev" && return

  # A device whose framework doesn't match (e.g. a newer Fire OS) makes the helper exit; retry rarely.
  recent "$STATE/$ip.refused" && return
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
# Optional phone keyboard, a web page that types into the TVs (watchdog/remote.py).
if [ -n "${REMOTE_PORT:-}" ]; then
  python3 "$APP/watchdog/remote.py" &
  if [ -n "${REMOTE_PASSWORD:-}" ]; then log "phone keyboard on port $REMOTE_PORT"
  else log "phone keyboard on port $REMOTE_PORT, without a password: anyone who can reach it can use it"; fi
fi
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
