#!/bin/sh
# Keeps HomeRedirect running on each device in $DEVICES: starts it after a reboot or power cut and pushes
# changed rules (picked up live) or a new dex (helper restarted).
set -u
APP="${APP:-/app}"
DIR=/data/local/tmp
INTERVAL="${INTERVAL:-60}"

log() { echo "$(date '+%F %T') $*"; }
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }
remote_md5() { adb -s "$1" shell md5sum "$2" 2>/dev/null | cut -d' ' -f1; }

adb start-server >/dev/null 2>&1
while true; do
  for ip in $DEVICES; do
    tv="$ip:5555"
    adb connect "$tv" >/dev/null 2>&1
    [ "$(adb -s "$tv" get-state 2>/dev/null)" = device ] || continue

    rules="$APP/rules.conf"
    [ -f "$APP/rules-$ip.conf" ] && rules="$APP/rules-$ip.conf"
    if [ "$(md5 "$rules")" != "$(remote_md5 "$tv" "$DIR/homeredirect.conf")" ]; then
      adb -s "$tv" push "$rules" "$DIR/homeredirect.conf" >/dev/null && log "$ip: pushed $(basename "$rules")"
    fi
    if [ "$(md5 "$APP/homeredirect.dex")" != "$(remote_md5 "$tv" "$DIR/homeredirect.dex")" ]; then
      adb -s "$tv" push "$APP/homeredirect.dex" "$DIR/homeredirect.dex" >/dev/null && log "$ip: pushed new dex"
      adb -s "$tv" shell 'pid=$(pidof homeredirect) && kill $pid' >/dev/null 2>&1
      sleep 1
    fi
    if ! adb -s "$tv" shell pidof homeredirect >/dev/null 2>&1; then
      adb -s "$tv" shell "CLASSPATH=$DIR/homeredirect.dex nohup app_process /system/bin --nice-name=homeredirect \
        HomeRedirect $DIR/homeredirect.conf > $DIR/homeredirect.log 2>&1 &"
      log "$ip: started helper"
    fi
  done
  sleep "$INTERVAL"
done
