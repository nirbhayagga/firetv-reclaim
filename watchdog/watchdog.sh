#!/bin/sh
# Looks after each device in $DEVICES (space-separated, ip or ip:port):
# - runs setup.sh once on a device that hasn't been set up (SETUP=0 turns this off)
# - starts HomeRedirect after a reboot or power cut, pushes changed rules (picked up live) or a new
#   dex (helper restarted)
# - copies $MEDIA/all and $MEDIA/<ip> to the screensaver when they change
# - with REMOTE_PORT set, serves a phone keyboard page for typing into the TVs
# Settings and rules come from $CONFIG_DIR (firetv.conf, firetv-<ip>.conf, rules.conf, rules-<ip>.conf)
# on top of the image defaults, the same way setup.sh reads them.
#
# Every FAST seconds it checks whether each device is up, has rebooted and runs the helper, so the
# helper is back within seconds of a reboot. The rest (setup, apps, screensaver timing, media, rules,
# dex) runs every INTERVAL seconds, right after a reboot, and when the phone page saves settings.
# While Home Assistant or the phone page is watching a device, the quick check also reads whether its
# screen is on, the app in front and whether it's playing.
set -u -o pipefail
APP="${APP:-/app}"
export CONFIG_DIR="${CONFIG_DIR:-/config}" MEDIA="${MEDIA:-/media}" DATA="${DATA:-/data}" ADB="${ADB:-adb}"
export STATE="${STATE:-/tmp/firetv-watchdog}"
FAST="${FAST:-10}"
INTERVAL="${INTERVAL:-60}"
SETUP="${SETUP:-1}"
RETRY_REFUSED="${RETRY_REFUSED:-3600}"
DIR=/data/local/tmp
mkdir -p "$STATE"

log() { echo "$(date '+%F %T') $*"; }
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
remote_md5() { adb -s "$1" shell md5sum "$2" 2>/dev/null | cut -d' ' -f1; }
running() { adb -s "$1" shell pidof homeredirect >/dev/null 2>&1; }
# True if <state file> was written less than RETRY_REFUSED seconds ago.
recent() { [ -f "$1" ] && [ $(( $(date +%s) - $(cat "$1") )) -lt "$RETRY_REFUSED" ]; }
# A device in deep sleep is off the network; find out in 2 seconds instead of waiting on adb.
reachable() { timeout 2 bash -c ": < /dev/tcp/$1/$2" 2>/dev/null; }
# For the phone page and Home Assistant: reachable (1/0), helper running (1/0/-), boot time, check time,
# then if watched: wakefulness (Awake, Asleep, Dreaming = screensaver), app in front, its PlaybackState.
status() { echo "$2 $3 $4 $(date +%s) ${5:--} ${6:--} ${7:--}" > "$STATE/$1.status"; }
# remote.py touches <ip>.wanted whenever someone asks for the status.
watched() { [ -n "$(find "$STATE/$1.wanted" -mmin -2 2>/dev/null)" ]; }
# Device side: the resumed app, then the playback state of its media session, if it has one.
READ_STATE='app=$(dumpsys activity activities | sed -n "s/.*mResumedActivity: ActivityRecord{[^ ]* [^ ]* \([^/ ]*\).*/\1/p" | head -1)
  play=; [ -n "$app" ] && play=$(dumpsys media_session | grep -A 100 "Sessions Stack" | grep -A 100 "package=$app\$" | grep -m 1 -o "state=PlaybackState {state=[0-9]*" | grep -o "[0-9]*\$")
  echo wake=$(dumpsys power | sed -n "s/^ *mWakefulness=//p" | head -1) app=$app play=$play'
field() { echo "$probe" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# A full check is due when the helper should run but doesn't, settings were saved, or every INTERVAL.
# No rules (e.g. the minimal preset) means no helper is wanted.
due() {
  { [ -z "$pid" ] && [ -s "$STATE/$ip.rules" ] && ! recent "$STATE/$ip.refused"; } ||
    [ -f "$STATE/$ip.apply" ] ||
    [ $(( $(date +%s) - $(cat "$STATE/$ip.full" 2>/dev/null || echo 0) )) -ge "$INTERVAL" ]
}

# The quick check. Leaves the device connected; the caller disconnects.
check() { # <ip> <ip:port>
  ip="$1"; dev="$2"
  if ! reachable "$ip" "${dev##*:}"; then status "$ip" 0 - -; return; fi
  timeout 5 adb connect "$dev" >/dev/null 2>&1
  state=$(adb -s "$dev" get-state 2>&1)
  case "$state" in
    device) rm -f "$STATE/$ip.unauthorized" ;;
    *unauthorized*)
      [ -f "$STATE/$ip.unauthorized" ] || log "$ip: waiting for 'Allow USB debugging' on the screen (tick 'Always allow')"
      touch "$STATE/$ip.unauthorized"; status "$ip" 1 - -; return ;;
    *) status "$ip" 1 - -; return ;;  # e.g. a desktop holds the device's one ADB slot
  esac

  # One round trip: the boot id changes on every boot.
  read_state=; watched "$ip" && read_state="; $READ_STATE"
  probe=$(adb -s "$dev" shell 'echo boot=$(cat /proc/sys/kernel/random/boot_id) done=$(getprop sys.boot_completed) up=$(cut -d. -f1 /proc/uptime) pid=$(pidof homeredirect)'"$read_state" 2>/dev/null | tr -d '\r')
  boot=$(field boot); up=$(field up); pid=$(field pid)
  [ -n "$boot" ] && [ -n "$up" ] || return
  booted=$(( $(date +%s) - up ))
  status "$ip" 1 "$([ -n "$pid" ] && echo 1 || echo 0)" "$booted" "$(field wake)" "$(field app)" "$(field play)"
  if [ "$boot" != "$(cat "$STATE/$ip.boot" 2>/dev/null)" ]; then
    [ -f "$STATE/$ip.boot" ] && log "$ip: rebooted ${up}s ago"
    echo "$boot" > "$STATE/$ip.boot"
    rm -f "$STATE/$ip.full"
  fi
  [ "$(field done)" = 1 ] || return  # still booting
  due || return
  rm -f "$STATE/$ip.apply"
  date +%s > "$STATE/$ip.full"
  full
}

full() { # uses check's ip, dev and booted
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

  # Apps: install and uninstall when APPS or REMOVE change (and once after the container starts).
  sum=$(bash -c '. "$0/lib.sh" "$1" && echo "$APPS|$REMOVE"' "$APP" "$dev" 2>/dev/null | md5sum | cut -c1-32)
  if [ "$sum" != "$(cat "$STATE/$ip.apps" 2>/dev/null)" ]; then
    "$APP/apps.sh" "$dev" 2>&1 | while read -r line; do log "$ip: $line"; done && echo "$sum" > "$STATE/$ip.apps"
  fi

  # Screensaver timing, if Aerial Views is managed: set when it changes (and once after the container starts).
  sum=$(bash -c '. "$0/lib.sh" "$1" && case " $APPS " in *" aerialviews "*) echo "$SCREENSAVER_START_MIN $SCREENSAVER_RUN_SEC" ;; esac' "$APP" "$dev" 2>/dev/null)
  if [ -n "$sum" ] && [ "$sum" != "$(cat "$STATE/$ip.timing" 2>/dev/null)" ]; then
    "$APP/screensaver.sh" "$dev" timing 2>&1 | while read -r line; do log "$line"; done && echo "$sum" > "$STATE/$ip.timing"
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
    status "$ip" 1 1 "$booted" "$(field wake)" "$(field app)" "$(field play)"
    log "$ip: started helper, $(( $(date +%s) - booted ))s after boot"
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
    # The phone page takes the same lock, so a disconnect here never cuts off one of its commands.
    (
      flock 9
      check "$ip" "$dev"
      # Fire OS accepts one ADB client at a time; let go so a desktop can connect between checks.
      adb disconnect "$dev" >/dev/null 2>&1
    ) 9> "$STATE/$ip.lock"
  done
  sleep "$FAST" &
  wait $!
done
