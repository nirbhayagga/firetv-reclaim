#!/usr/bin/env bash
# Controls the HomeRedirect helper on a Fire TV device.
# Usage: ./homeredirect.sh <device-ip>[:port] deploy|start|stop|restart|status|log|debug|pause|resume|rules
#   deploy   push homeredirect.dex + the rules and (re)start
#   debug    restart with logging of every launch and remote button (to map a new remote)
#   pause    keep running but let everything through; resume undoes it
#   rules    print the rules the device gets: rules-<ip>.conf, rules.conf, then HOME_APP and BUTTONS
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../lib.sh" "${1:?usage: $0 <device-ip> deploy|start|stop|restart|status|log|debug|pause|resume|rules}"
DIR=/data/local/tmp
# Device-side: kill the key-watcher logcats (they carry the "notify callbacks" log filter).
KILL_WATCHERS='for p in $(pidof logcat); do grep -q "notify callbacks" /proc/$p/cmdline 2>/dev/null && kill $p; done'

# App names from apps.conf are turned into packages; everything else passes through.
rules() {
  local f when target b
  for f in "$CONFIG_DIR/rules-$IP.conf" "$HERE/rules-$IP.conf" "$CONFIG_DIR/rules.conf" "$HERE/rules.conf"; do
    [[ -f "$f" ]] || continue
    while read -r when target _; do
      [[ -z "$when" || "$when" == \#* ]] && continue
      [[ "$when" == home || "$when" == key:* || "$when" == *\|* ]] || when=$(app_package "$when")
      echo "$when $(app_target "$target")"
    done < "$f"
  done | awk '!seen[$0]++'
  [[ -n "${HOME_APP:-}" ]] && echo "home $(app_target "$HOME_APP")"
  for b in ${BUTTONS:-}; do echo "key:${b%%=*} $(app_target "${b#*=}")"; done
  true
}

start() { # [-v]
  a shell "pidof homeredirect >/dev/null && exit 0; CLASSPATH=$DIR/homeredirect.dex nohup app_process /system/bin \
    --nice-name=homeredirect HomeRedirect $DIR/homeredirect.conf ${1:-} > $DIR/homeredirect.log 2>&1 &"
  sleep 2
  status
}
# Also stops the helper's key-watcher logcat, which outlives it otherwise.
stop() { a shell "pid=\$(pidof homeredirect) && kill \$pid; $KILL_WATCHERS; true"; }
status() {
  local pid
  pid=$(run pidof homeredirect || true)
  if [[ -n "$pid" ]]; then echo "running (pid $pid)"; else echo "not running"; fi
  a shell "tail -3 $DIR/homeredirect.log 2>/dev/null"
}

[[ "${2:-}" == rules ]] && { rules; exit; }
connect
case "${2:-}" in
  deploy)
    a push "$HERE/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null 2>&1
    tmp=$(mktemp)
    rules > "$tmp"
    a push "$tmp" "$DIR/homeredirect.conf" >/dev/null 2>&1
    rm -f "$tmp"
    stop; sleep 1; start ;;
  start) start ;;
  stop) stop; status ;;
  restart) stop; sleep 1; start ;;
  debug)
    stop; sleep 1; start -v
    echo "Logging every app launch and remote button. Press buttons, then: $0 $TV log ('restart' ends debug)" ;;
  status) status ;;
  log) a shell cat "$DIR/homeredirect.log" ;;
  pause) a shell touch "$DIR/homeredirect.off"; echo paused ;;
  resume) a shell rm -f "$DIR/homeredirect.off"; echo resumed ;;
  *) echo "usage: $0 <device-ip> deploy|start|stop|restart|status|log|debug|pause|resume|rules"; exit 1 ;;
esac
