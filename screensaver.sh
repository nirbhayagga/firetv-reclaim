#!/usr/bin/env bash
# Aerial Views as the screensaver, set to what each device's screen can show, plus your own media.
# Settings are in firetv.conf (SCREENSAVER_*, MEDIA_RESERVE_MB).
# Usage: ./screensaver.sh <device-ip>[:port] apply|timing|media|restore
#   apply    make Aerial Views the screensaver, set its timing, and import its settings: sources and
#            video quality for this screen
#   timing   only set when it starts and when the device sleeps (SCREENSAVER_START_MIN, SCREENSAVER_RUN_SEC)
#   media    copy media/all/ and media/<ip>/ to the device's Screensaver folder
#   restore  switch back to the screensaver and timing in setup's backup (Amazon's defaults without one)
set -euo pipefail
. "$(dirname "$0")/lib.sh" "${1:?usage: $0 <device-ip>[:port] apply|timing|media|restore}"

PKG=com.neilturner.aerialviews
AERIAL=$PKG/.ui.screensaver.DreamActivity
AMAZON=com.amazon.ftv.screensaver/.app.services.ScreensaverService
DIR=/sdcard/Screensaver
SETTINGS=/sdcard/Download/firetv-reclaim.avsettings
APPLIED=/data/local/tmp/firetv-reclaim.screensaver  # what apply last imported, so the watchdog knows when to redo it
q() { printf "'%s'" "${1//\'/\'\\\'\'}"; } # quote a path for the device shell

# Fire OS 7.6 also reads contextual_screen_off_timeout, and 8.1's Ambient Experience overrides the
# screensaver unless it's off (both from Aerial Views' docs); Fire OS 6 ignores them.
set_screensaver() { # <component> <ambient 0|1>
  for k in screensaver_components screensaver_default_component; do run settings put secure "$k" "$1"; done
  run settings put secure screensaver_enabled 1
  run settings put secure amazon_ambient_enabled "$2"
}
set_timing() { # <start ms> <sleep ms, -1 never>
  run settings put system screen_off_timeout "$1"
  run settings put secure contextual_screen_off_timeout "$1"
  run settings put secure sleep_timeout "$2"
}

# The screensaver starts after SCREENSAVER_START_MIN idle; the device sleeps SCREENSAVER_RUN_SEC later.
timing() {
  local sleep_ms=-1
  ((SCREENSAVER_RUN_SEC > 0)) && sleep_ms=$(((SCREENSAVER_START_MIN * 60 + SCREENSAVER_RUN_SEC) * 1000))
  set_timing $((SCREENSAVER_START_MIN * 60000)) "$sleep_ms"
  echo "$IP: screensaver starts after ${SCREENSAVER_START_MIN} min idle, then the device sleeps after $(
    ((SCREENSAVER_RUN_SEC > 0)) && echo "${SCREENSAVER_RUN_SEC} s" || echo never)"
}

# The largest display mode, HDR types and hardware HEVC, from DisplayCaps in the helper dex.
caps() {
  a push "$ROOT/homeredirect/homeredirect.dex" /data/local/tmp/displaycaps.dex >/dev/null 2>&1
  run "CLASSPATH=/data/local/tmp/displaycaps.dex app_process /system/bin DisplayCaps; rm -f /data/local/tmp/displaycaps.dex"
}

# Aerial Views settings in its .avsettings import format.
settings_file() { # <caps>
  local height=0 hevc=0 res sdr apple src
  [[ $1 =~ height=([0-9]+) ]] && height=${BASH_REMATCH[1]}
  [[ $1 =~ hevc=1 ]] && hevc=1
  res=$( ((height >= 2160)) && echo 4K || echo 1080)
  # Every source has HEVC SDR; Apple's HDR versions are Dolby Vision, so HDR10-only screens get SDR.
  if ((hevc)); then sdr=VIDEO_${res}_SDR; else sdr=VIDEO_1080_H264; fi
  apple=$sdr
  [[ $hevc == 1 && $1 =~ hdr=[a-z0-9,]*dv ]] && apple=VIDEO_${res}_HDR
  if [[ "$SCREENSAVER_QUALITY" != auto ]]; then apple=$SCREENSAVER_QUALITY; sdr=${SCREENSAVER_QUALITY/_HDR/_SDR}; fi
  for src in apple amazon comm1 comm2 local; do
    if [[ " $SCREENSAVER_SOURCES " == *" $src "* ]]; then
      echo "bool_${src}_videos_enabled=true"
    else
      echo "bool_${src}_videos_enabled=false"
    fi
  done
  echo "string_apple_videos_quality=$apple"
  echo "string_comm1_videos_quality=$sdr"
  echo "string_comm2_videos_quality=$sdr"
  # Amazon's set is HEVC only
  [[ $sdr == *H264 ]] && echo "bool_amazon_videos_enabled=false" || echo "string_amazon_videos_quality=$sdr"
  echo "string_local_videos_search_type=FOLDER_ACCESS"
  echo "string_local_videos_legacy_volume=/storage/emulated/0"
  echo "string_local_videos_legacy_volume_label=Internal storage"
  echo "string_local_videos_legacy_folder=/Screensaver"
  echo "bool_local_videos_legacy_search_subfolders=true"
  echo "stringset_local_media_selection=VIDEOS|||PHOTOS"
}

# Opens the settings file in Aerial Views and presses IMPORT (merging, not clearing), checking focus
# before each key press. Prints "imported" on success.
import_settings() {
  run "focused() { uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1; tr '>' '\n' < /data/local/tmp/ui.xml | grep 'focused=\"true\"' | grep -o 'resource-id=\"[^\"]*\"'; }
    input keyevent WAKEUP; am force-stop $PKG
    am start -a android.intent.action.VIEW -d file://$SETTINGS -t application/avsettings -n $PKG/.ui.MainActivity >/dev/null
    sleep 4
    for k in DPAD_DOWN DPAD_RIGHT DPAD_RIGHT done; do
      case \"\$(focused)\" in *id/button1*) input keyevent DPAD_CENTER; sleep 2; echo imported; break ;; esac
      [ \$k = done ] || { input keyevent \$k; sleep 1; }
    done
    rm -f /data/local/tmp/ui.xml; am force-stop $PKG; input keyevent HOME"
}

apply() {
  installed $PKG || { echo "$IP: Aerial Views isn't installed (add aerialviews to APPS)"; exit 1; }
  local caps tmp
  caps=$(caps)
  tmp=$(mktemp)
  settings_file "$caps" > "$tmp"
  echo "$IP: $caps, Apple videos at $(grep -m1 apple_videos_quality "$tmp" | cut -d= -f2)"
  a push "$tmp" "$SETTINGS" >/dev/null 2>&1
  rm -f "$tmp"
  run pm grant $PKG android.permission.READ_EXTERNAL_STORAGE || true
  run mkdir -p "$DIR"
  set_screensaver "$AERIAL" 0
  timing
  if [[ "$(import_settings)" == *imported* ]]; then
    run rm -f "$SETTINGS"
    echo "$IP: Aerial Views is the screensaver, settings imported"
  else
    echo "$IP: Aerial Views is the screensaver; press IMPORT on the screen to apply its settings"
  fi
  run "echo $(echo "$SCREENSAVER_QUALITY $SCREENSAVER_SOURCES" | md5sum | cut -c1-32) > $APPLIED"
}

# A setting's original value from setup's backup of the device, or the Fire OS default given.
saved() { # <namespace> <key> <default>
  local v
  v=$(tr -d '\r' < "$DATA/backup/$IP/settings_$1.txt" 2>/dev/null | sed -n "s/^$2=//p" | head -1)
  echo "${v:-$3}"
}

# Mirrors media/all and media/<ip> to the device's Screensaver folder. Files that would leave less
# than MEDIA_RESERVE_MB free are skipped, so a big library can't fill the device.
media() {
  [[ -d "$MEDIA" ]] || { echo "$IP: no media folder at $MEDIA"; return; }
  local name src dest path size pushed=0 removed=0 skipped=0 mb=0 free
  for name in all "$IP"; do
    src="$MEDIA/$name"; dest="$DIR/$name"
    # Only folders that exist are mirrored (an empty one clears the device's copy); a missing one is
    # left alone, so a container without the media volume doesn't wipe the devices.
    [[ -d "$src" ]] || continue
    local -A have=() want=()
    while read -r size path; do [[ -n "$path" ]] && have[$path]=$size; done \
      < <(run "cd $(q "$dest") 2>/dev/null && find . -type f -exec stat -c '%s %n' {} +")
    while read -r size path; do want[$path]=$size; done \
      < <(cd "$src" && find . -type f ! -name '.*' -exec stat -c '%s %n' {} +)
    for path in "${!have[@]}"; do
      [[ "${want[$path]-}" == "${have[$path]}" ]] && continue
      run rm -f "$(q "$dest/${path#./}")"
      unset 'have[$path]'
      removed=$((removed + 1))
    done
    free=$(free_mb)  # read once per folder, then kept up to date from what's copied
    while read -r path; do
      [[ -z "$path" || -n "${have[$path]-}" ]] && continue
      size=${want[$path]}
      if ((size / 1048576 + MEDIA_RESERVE_MB > free)); then skipped=$((skipped + 1)); continue; fi
      a push "$src/${path#./}" "$dest/${path#./}" >/dev/null 2>&1
      pushed=$((pushed + 1)); mb=$((mb + size / 1048576)); free=$((free - size / 1048576 - 1))
    done < <(printf '%s\n' "${!want[@]}" | sort)
  done
  run "find $(q "$DIR") -mindepth 1 -depth -type d -exec rmdir {} + 2>/dev/null; true"
  echo "$IP: media: $pushed copied (${mb} MB), $removed removed, $skipped skipped to keep ${MEDIA_RESERVE_MB} MB free; $(free_mb) MB free"
}

connect
case "${2:-}" in
  apply) apply ;;
  timing) timing ;;
  media) media ;;
  restore)
    set_screensaver "$(saved secure screensaver_components "$AMAZON")" "$(saved secure amazon_ambient_enabled 1)"
    set_timing "$(saved system screen_off_timeout 300000)" "$(saved secure sleep_timeout 840000)"
    run rm -f "$APPLIED"
    echo "$IP: the original screensaver and timing are back" ;;
  *) echo "usage: $0 <device-ip>[:port] apply|timing|media|restore"; exit 1 ;;
esac
