#!/bin/sh
# Looks after each device in $DEVICES (space-separated, ip or ip:port):
# - runs setup.sh once on a device that hasn't been set up (SETUP=0 turns this off)
# - starts HomeRedirect after a reboot or power cut, pushes changed rules (picked up live) or a new
#   dex (helper restarted), and stops the helper when a device no longer has rules
# - installs and removes apps, and sets the screensaver up, when their settings change
# - copies $MEDIA/all and $MEDIA/<ip> to the screensaver when they change
# - with REMOTE_PORT set, serves a phone keyboard page for typing into the TVs
# - with NOTIFY_URL set, posts a line there (ntfy, a Home Assistant webhook) when a device needs you
# Settings and rules come from $CONFIG_DIR (firetv.conf, firetv-<ip>.conf, rules.conf, rules-<ip>.conf)
# on top of the image defaults, the same way setup.sh reads them.
#
# Each device has its own loop. Every FAST seconds it checks whether the device is up, has rebooted and
# runs the helper, so the helper is back within seconds of a reboot. The rest (setup, apps, screensaver,
# media, rules, dex) runs every INTERVAL seconds, right after a reboot, and when the phone page saves
# settings. While Home Assistant or the phone page is watching a device, the quick check also reads
# whether its screen is on, the app in front and whether it's playing.
set -u -o pipefail
APP="${APP:-/app}"
export CONFIG_DIR="${CONFIG_DIR:-/config}" MEDIA="${MEDIA:-/media}" DATA="${DATA:-/data}" ADB="${ADB:-adb}"
export STATE="${STATE:-/tmp/firetv-watchdog}"
FAST="${FAST:-10}"
INTERVAL="${INTERVAL:-60}"
SETUP="${SETUP:-1}"
RETRY_REFUSED="${RETRY_REFUSED:-3600}"
NOTIFY_URL="${NOTIFY_URL:-}"
DIR=/data/local/tmp
HR="$APP/homeredirect/homeredirect.sh"
mkdir -p "$STATE"

log() { echo "$(date '+%F %T') $*"; }
# Logs, and with NOTIFY_URL set also posts the line there (busybox wget in the image; GNU wget elsewhere).
notify() {
  log "$*"
  [ -n "$NOTIFY_URL" ] || return 0
  wget -q -O /dev/null -T 5 --header "Title: firetv-reclaim" --post-data "$*" "$NOTIFY_URL" >/dev/null 2>&1 &
}
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
remote_md5() { adb -s "$1" shell md5sum "$2" 2>/dev/null | cut -d' ' -f1; }
remote_cat() { adb -s "$1" shell cat "$2" 2>/dev/null | tr -d '\r'; }
running() { adb -s "$1" shell pidof homeredirect >/dev/null 2>&1; }
# True if <state file> was written less than RETRY_REFUSED seconds ago.
recent() { [ -f "$1" ] && [ $(( $(date +%s) - $(cat "$1") )) -lt "$RETRY_REFUSED" ]; }
# A device in deep sleep is off the network; find out in 2 seconds instead of waiting on adb.
reachable() { timeout 2 bash -c ": < /dev/tcp/$1/$2" 2>/dev/null; }
# For the phone page and Home Assistant: reachable (1/0); helper (1 running, 0 not, n none wanted,
# u waiting for "Allow USB debugging", - another computer holds ADB); boot time; check time; then if
# watched: wakefulness (Awake, Asleep, Dreaming = screensaver), app in front, its PlaybackState, the
# playback position in ms, and what's playing (the media session's description, hex-encoded).
status() { echo "$2 $3 $4 $(date +%s) ${5:--} ${6:--} ${7:--} ${8:--} ${9:--}" > "$STATE/$1.status"; }
# remote.py touches <ip>.wanted whenever someone asks for the status.
watched() { [ -n "$(find "$STATE/$1.wanted" -mmin -2 2>/dev/null)" ]; }
# Device side: the resumed app, then its media session, if it has one: the playback state, the
# position, and what's playing ("Title, Artist, Album", hex-encoded so it fits in one word).
# The session keeps the position at its last update (elapsedRealtime, which /proc/uptime matches), and
# apps like YouTube only update on play/pause, so the time played since is added while it plays.
# Fire OS 6 prints "metadata:size=", newer Android "metadata: size=".
READ_STATE='app=$(dumpsys activity activities | sed -n "s/.*mResumedActivity: ActivityRecord{[^ ]* [^ ]* \([^/ ]*\).*/\1/p" | head -1)
  play=; pos=; meta=
  if [ -n "$app" ]; then
    sess=$(dumpsys media_session | grep -A 100 "Sessions Stack" | grep -A 100 "package=$app\$")
    ps=$(echo "$sess" | grep -m 1 -o "state=PlaybackState {[^}]*}")
    play=$(echo "$ps" | sed -n "s/.*{state=\([0-9]*\).*/\1/p")
    pos=$(echo "$ps" | sed -n "s/.*{state=[0-9]*, position=\([0-9]*\).*/\1/p")
    upd=$(echo "$ps" | sed -n "s/.*, updated=\([0-9]*\).*/\1/p")
    spd=$(echo "$ps" | sed -n "s/.*, speed=\([0-9]*\)\..*/\1/p")
    if [ "$play" = 3 ] && [ -n "$pos" ] && [ -n "$upd" ] && [ -n "$spd" ]; then
      u=$(cut -d" " -f1 /proc/uptime); now=${u%.*}${u#*.}0
      [ "$now" -gt "$upd" ] && pos=$((pos + spd * (now - upd)))
    fi
    meta=$(echo "$sess" | grep -m 1 "metadata: *size=" | sed "s/.*description=//" | od -An -tx1 | tr -d " \n")
  fi
  echo wake=$(dumpsys power | sed -n "s/^ *mWakefulness=//p" | head -1) app=$app play=$play pos=$pos meta=$meta'
field() { echo "$probe" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
# The settings as lib.sh reads them for this device, printed by <bash code>.
setting() { bash -c '. "$0/lib.sh" "$1" >/dev/null && eval "$2"' "$APP" "$dev" "$1" 2>/dev/null; }
# What the status says about the helper: running, not running, or none wanted (no rules).
helper_state() {
  if [ -n "$pid" ]; then echo 1
  elif [ -f "$STATE/$ip.rules" ] && [ ! -s "$STATE/$ip.rules" ]; then echo n
  else echo 0; fi
}
# A full check is due when the helper should run but doesn't, settings were saved, an update was asked
# for, or every INTERVAL. No rules (e.g. the minimal preset) means no helper is wanted.
due() {
  { [ -z "$pid" ] && [ -s "$STATE/$ip.rules" ] && ! recent "$STATE/$ip.refused"; } ||
    [ -f "$STATE/$ip.apply" ] || [ -f "$STATE/$ip.update" ] ||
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
      [ -f "$STATE/$ip.unauthorized" ] || notify "$ip: waiting for 'Allow USB debugging' on the screen (tick 'Always allow')"
      touch "$STATE/$ip.unauthorized"; status "$ip" 1 u -; return ;;
    *) status "$ip" 1 - -; return ;;  # e.g. a desktop holds the device's one ADB slot
  esac

  # One round trip: the boot id changes on every boot.
  read_state=; watched "$ip" && read_state="; $READ_STATE"
  probe=$(adb -s "$dev" shell 'echo boot=$(cat /proc/sys/kernel/random/boot_id) done=$(getprop sys.boot_completed) up=$(cut -d. -f1 /proc/uptime) pid=$(pidof homeredirect)'"$read_state" 2>/dev/null | tr -d '\r')
  boot=$(field boot); up=$(field up); pid=$(field pid)
  [ -n "$boot" ] && [ -n "$up" ] || return
  booted=$(( $(date +%s) - up ))
  status "$ip" 1 "$(helper_state)" "$booted" "$(field wake)" "$(field app)" "$(field play)" "$(field pos)" "$(field meta)"
  if [ "$boot" != "$(cat "$STATE/$ip.boot" 2>/dev/null)" ]; then
    [ -f "$STATE/$ip.boot" ] && log "$ip: rebooted ${up}s ago"
    echo "$boot" > "$STATE/$ip.boot"
    rm -f "$STATE/$ip.full"
  fi
  [ "$(field "done")" = 1 ] || return  # still booting
  due || return
  if [ -f "$STATE/$ip.apply" ]; then
    # Saved settings: try again what failed. "Apply again" (the file says all): forget what was applied.
    rm -f "$STATE/$ip.appsfail"
    if [ "$(cat "$STATE/$ip.apply")" = all ]; then
      rm -f "$STATE/$ip.apps" "$STATE/$ip.timing" "$STATE/$ip.media"
      adb -s "$dev" shell rm -f "$DIR/firetv-reclaim.screensaver" >/dev/null 2>&1
    fi
    rm -f "$STATE/$ip.apply"
  fi
  # "Update apps": taken here, so a device that isn't set up yet doesn't get a full check every FAST seconds.
  update=0
  if [ -f "$STATE/$ip.update" ]; then rm -f "$STATE/$ip.update"; update=1; fi
  date +%s > "$STATE/$ip.full"
  full
}

full() { # uses check's ip, dev, pid and booted
  if [ "$SETUP" = 1 ]; then
    marker=$(adb -s "$dev" shell "[ -f $DIR/firetv-reclaim.setup ] && echo yes || echo no" 2>/dev/null | tr -d '\r')
    case "$marker" in
      yes) ;;
      no)
        recent "$STATE/$ip.setupfail" && return
        log "$ip: not set up yet, running setup.sh"
        if "$APP/setup.sh" "$dev" 2>&1 | sed "s/^/$ip: /"; then
          rm -f "$STATE/$ip.setupfail"; log "$ip: setup done"
        else
          date +%s > "$STATE/$ip.setupfail"; notify "$ip: setup failed, retrying in ${RETRY_REFUSED}s"
        fi
        return ;;
      *) return ;;  # ADB didn't answer; next time
    esac
  fi

  # Media: sync when the files for this device change (and once after the container starts).
  if [ -d "$MEDIA" ]; then
    sum=$(find "$MEDIA/all" "$MEDIA/$ip" -type f -exec stat -c '%s %n' {} + 2>/dev/null | sort | md5sum | cut -c1-32)
    if [ "$sum" != "$(cat "$STATE/$ip.media" 2>/dev/null)" ]; then
      "$APP/screensaver.sh" "$dev" media | while read -r line; do log "$line"; done && echo "$sum" > "$STATE/$ip.media"
    fi
  fi

  # Apps: an update when asked for; installs and uninstalls when APPS or REMOVE change (and once after
  # the container starts). A failed install or download is tried again after RETRY_REFUSED, or when
  # settings are saved.
  if [ "$update" = 1 ]; then
    log "$ip: updating apps"
    "$APP/apps.sh" "$dev" update 2>&1 | while read -r line; do log "$ip: $line"; done
  fi
  sum=$(setting 'echo "$APPS|$REMOVE"' | md5sum | cut -c1-32)
  if [ "$sum" != "$(cat "$STATE/$ip.apps" 2>/dev/null)" ] && ! recent "$STATE/$ip.appsfail"; then
    if "$APP/apps.sh" "$dev" 2>&1 | while read -r line; do log "$ip: $line"; done; then
      echo "$sum" > "$STATE/$ip.apps"
    else
      date +%s > "$STATE/$ip.appsfail"; notify "$ip: not every app could be installed, trying again in ${RETRY_REFUSED}s"
    fi
  fi

  # Screensaver, if Aerial Views is managed. Timing: set when it changes (and once after the container
  # starts). Sources and quality: applied when they change; the device keeps a note of what it got
  # (screensaver.sh writes it), so a container restart doesn't open the app on screen again.
  sum=$(setting 'case " $APPS " in *" aerialviews "*) echo "$SCREENSAVER_START_MIN $SCREENSAVER_RUN_SEC" ;; esac')
  if [ -n "$sum" ]; then
    want=$(setting 'echo "$SCREENSAVER_QUALITY $SCREENSAVER_SOURCES"' | md5sum | cut -c1-32)
    if ! recent "$STATE/$ip.appsfail" && [ "$want" != "$(remote_cat "$dev" "$DIR/firetv-reclaim.screensaver")" ]; then
      # apply sets the timing as well, so it isn't set (and logged) twice
      "$APP/screensaver.sh" "$dev" apply 2>&1 | while read -r line; do log "$line"; done && echo "$sum" > "$STATE/$ip.timing"
    elif [ "$sum" != "$(cat "$STATE/$ip.timing" 2>/dev/null)" ]; then
      "$APP/screensaver.sh" "$dev" timing 2>&1 | while read -r line; do log "$line"; done && echo "$sum" > "$STATE/$ip.timing"
    fi
  fi

  # Rules from the settings; none (e.g. the minimal preset) means no helper, so one still running with
  # old rules is stopped.
  rules="$STATE/$ip.rules"
  "$HR" "$dev" rules > "$rules" || { log "$ip: can't build rules, check the settings"; return; }
  if [ ! -s "$rules" ]; then
    if [ -n "$pid" ]; then
      "$HR" "$dev" stop >/dev/null 2>&1 && log "$ip: no rules any more, stopped helper"
      status "$ip" 1 n "$booted" "$(field wake)" "$(field app)" "$(field play)" "$(field pos)" "$(field meta)"
    fi
    return
  fi
  if [ "$(md5 "$rules")" != "$(remote_md5 "$dev" "$DIR/homeredirect.conf")" ]; then
    adb -s "$dev" push "$rules" "$DIR/homeredirect.conf" >/dev/null 2>&1 && log "$ip: pushed new rules"
  fi
  if [ "$(md5 "$APP/homeredirect/homeredirect.dex")" != "$(remote_md5 "$dev" "$DIR/homeredirect.dex")" ]; then
    adb -s "$dev" push "$APP/homeredirect/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null 2>&1 && log "$ip: pushed new dex"
    "$HR" "$dev" stop >/dev/null 2>&1
    rm -f "$STATE/$ip.refused"
    sleep 1
  fi

  running "$dev" && return

  # A device whose framework doesn't match (e.g. a newer Fire OS) makes the helper exit; retry rarely.
  recent "$STATE/$ip.refused" && return
  "$HR" "$dev" start >/dev/null 2>&1
  sleep 1
  if running "$dev"; then
    rm -f "$STATE/$ip.refused"
    status "$ip" 1 1 "$booted" "$(field wake)" "$(field app)" "$(field play)" "$(field pos)" "$(field meta)"
    log "$ip: started helper, $(( $(date +%s) - booted ))s after boot"
  else
    date +%s > "$STATE/$ip.refused"
    notify "$ip: helper exited, retrying in ${RETRY_REFUSED}s: $(remote_cat "$dev" "$DIR/homeredirect.log" | tail -1)"
  fi
}

# One device: a quick check every FAST seconds. The phone page takes the same lock, so a disconnect
# here never cuts off one of its commands.
watch() { # <ip> <ip:port>
  while true; do
    (
      flock 9
      check "$1" "$2"
      # Fire OS accepts one ADB client at a time; let go so a desktop can connect between checks.
      adb disconnect "$2" >/dev/null 2>&1
    ) 9> "$STATE/$1.lock"
    sleep "$FAST"
  done
}

# As PID 1 in a container, exit on docker stop instead of waiting to be killed.
pids=
trap 'kill $pids >/dev/null 2>&1; adb kill-server >/dev/null 2>&1; exit 0' TERM INT
adb start-server >/dev/null 2>&1
log "watching: ${DEVICES:?set DEVICES to the Fire TV IPs}"
# Optional phone keyboard, a web page that types into the TVs (watchdog/remote.py).
if [ -n "${REMOTE_PORT:-}" ]; then
  python3 "$APP/watchdog/remote.py" &
  pids="$pids $!"
  if [ -n "${REMOTE_PASSWORD:-}" ]; then log "phone keyboard on port $REMOTE_PORT"
  else log "phone keyboard on port $REMOTE_PORT, without a password: anyone who can reach it can use it"; fi
fi
# Each device gets its own loop, so a slow full check (a setup, a big media copy) on one device
# doesn't hold up the others' quick checks.
for d in $DEVICES; do
  case "$d" in *:*) ip="${d%%:*}"; dev="$d" ;; *) ip="$d"; dev="$d:5555" ;; esac
  watch "$ip" "$dev" &
  pids="$pids $!"
done
wait
