#!/usr/bin/env bash
# Controls the HomeRedirect helper on a Fire TV device.
# Usage: ./homeredirect.sh <device-ip>[:port] deploy|start|stop|restart|status|log|debug|pause|resume [rules.conf]
#   deploy   push homeredirect.dex + rules (default ./rules.conf) and (re)start
#   debug    restart with logging of every launch and remote button (to map a new remote)
#   pause    keep running but let everything through; resume undoes it
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ADB="${ADB:-$HERE/../tools/platform-tools/adb}"
TV="${1:?usage: $0 <device-ip> deploy|start|stop|restart|status|log|debug|pause|resume [rules.conf]}"
[[ "$TV" == *:* ]] || TV="$TV:5555"
RULES="${3:-$HERE/rules.conf}"
DIR=/data/local/tmp
a() { "$ADB" -s "$TV" "$@"; }

start() { # [-v]
  a shell "pidof homeredirect >/dev/null && exit 0; CLASSPATH=$DIR/homeredirect.dex nohup app_process /system/bin \
    --nice-name=homeredirect HomeRedirect $DIR/homeredirect.conf ${1:-} > $DIR/homeredirect.log 2>&1 &"
  sleep 2
  status
}
stop() { a shell "pid=\$(pidof homeredirect) && kill \$pid; true"; }
status() {
  local pid
  pid=$(a shell pidof homeredirect | tr -d '\r')
  if [[ -n "$pid" ]]; then echo "running (pid $pid)"; else echo "not running"; fi
  a shell "tail -3 $DIR/homeredirect.log 2>/dev/null"
}

"$ADB" connect "$TV" >/dev/null
# Fire OS accepts one ADB client at a time; release the device for the watchdog when done.
trap '"$ADB" disconnect "$TV" >/dev/null 2>&1' EXIT
case "${2:-}" in
  deploy)
    a push "$HERE/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null
    a push "$RULES" "$DIR/homeredirect.conf" >/dev/null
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
  *) echo "usage: $0 <device-ip> deploy|start|stop|restart|status|log|debug|pause|resume [rules.conf]"; exit 1 ;;
esac
