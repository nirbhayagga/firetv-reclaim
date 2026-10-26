#!/usr/bin/env bash
# Debloat a Fire TV device (lists built on a Toshiba 43LF621U19 Fire TV Edition, Fire OS 6.7.1.1;
# packages a device does not have are just skipped).
# Usage: ./firetv-debloat.sh apply|restore <tv-ip>[:port]
# Safe to re-run, e.g. after a factory reset or a Fire OS update that undoes things.
# KEEP, REMOVE and ANIMATION_SCALE in firetv.conf adjust it.
set -u
. "$(dirname "$0")/lib.sh" "${2:?usage: $0 apply|restore <tv-ip>[:port]}"

LOG="$DATA/logs/$IP.log"
SAVED="$DATA/backup/$IP/apks" # APKs of the apps this uninstalls, for restore
mkdir -p "$DATA/logs"
sh() { a shell "$@"; }
connect

# Copies an app's APK files (base and splits) into the backup before it's uninstalled.
save_apks() {
  local dir="$SAVED/$1" path
  [[ -n "$(ls "$dir"/*.apk 2>/dev/null)" ]] && return 0
  mkdir -p "$dir"
  for path in $(run pm path "$1" | sed 's/^package://'); do
    a pull "$path" "$dir/" >/dev/null 2>&1 || { rm -rf "$dir"; return 1; }
  done
}

# Telemetry, usage reporting, surveys
TELEMETRY=(
  com.amazon.logan com.amazon.dp.logger com.amazon.perfcollection
  com.amazon.wirelessmetrics.service com.amazon.ceviche com.amazon.tv.developer.dataservice
  com.amazon.connectivitydiag com.amazon.aria com.amazon.tv.fw.metrics
)
# Ads, sponsored content, shopping
ADS=(
  com.amazon.kso.blackbird com.amazon.hybridadidservice com.amazon.sneakpeek
  com.amazon.tv.democontent.provider com.amazon.shoptv.client com.amazon.shoptv.firetv.client
  com.amazon.device.sale.service
)
# Alexa (the core, com.amazon.vizzini, is persistent and Fire OS re-enables it at boot)
ALEXA=(
  com.amazon.alexa.externalmediaplayer.fireos com.amazon.alexamediaplayer.runtime.ftv
  com.amazon.tv.alexaalerts com.amazon.tv.alexanotifications com.amazon.alexa.datastore.app
  com.amazon.aiondec com.amazon.audiohome com.amazon.ods.kindleconnect
)
# Amazon apps: Prime Video, Freevee, miniTV, Music, Photos, Silk, Games, Kids, Channels, tutorials
AMAZON_APPS=(
  com.amazon.avl.ftv com.amazon.avod com.amazon.tv.support com.amazon.imdb.tv.android.app
  com.imdb.livingroom.firetv com.amazon.minitv.android.app com.amazon.bueller.music
  com.amazon.bueller.photos com.amazon.cloud9 com.amazon.gamehub com.amazon.tahoe
  com.amazon.hedwig com.amazon.firebat com.amazon.tv.livetv com.amazon.tmm.tutorial
  com.amazon.storm.lightning.tutorial com.amazon.tv.releasenotes
)
# Forced Fire OS update prompts
OTA=(com.amazon.tv.forcedotaupdater.v2)
DISABLE=("${TELEMETRY[@]}" "${ADS[@]}" "${ALEXA[@]}" "${AMAZON_APPS[@]}" "${OTA[@]}")

# Fire OS refuses to disable these ("protected package"), so they're barred from running in the background
PROTECTED=(
  com.amazon.device.crashmanager com.amazon.device.logmanager com.amazon.client.metrics
  com.amazon.adep com.amazon.diode com.fireos.usagestats.proxy com.amazon.ftvads.deeplinking
  com.amazon.tv.csapp com.amazon.device.software.ota com.amazon.device.software.ota.override
)

# Apps to uninstall: REMOVE in firetv.conf (none by default); their APKs are saved for restore
UNINSTALL=()
for n in $REMOVE; do UNINSTALL+=("$(app_package "$n")"); done

# Privacy settings (secure namespace)
PRIVACY=(
  limit_ad_tracking=1 amz_limit_ad_tracking=1 non_amz_limit_ad_tracking=1
  advertisingIdApp:interestBasedAds:value=0 USAGE_METRICS_UPLOAD_ENABLED=0
  usage_metrics_marketing_enabled=0 settingsApp:appUsageData:value=0
  settingsApp:deviceUsageData:value=0
)
# Featured content on Amazon's home: no video or sound autoplay (global namespace, Fire OS 7+)
FEATURED=(com.amazon.tv.settings.featured_item_video_enabled=0 com.amazon.tv.settings.featured_item_video_volume=0.0)

case "${1:-}" in
  apply)
    for kv in "${PRIVACY[@]}"; do sh settings put secure "${kv%%=*}" "${kv#*=}"; done
    for kv in "${FEATURED[@]}"; do sh settings put global "${kv%%=*}" "${kv#*=}"; done
    for ns in global system; do
      for k in window_animation_scale transition_animation_scale animator_duration_scale; do
        sh settings put "$ns" "$k" "$ANIMATION_SCALE"
      done
    done
    for p in "${DISABLE[@]}"; do
      keep "$p" && continue
      printf '%s\t%s\n' "$p" "$(sh pm disable-user --user 0 "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    for p in "${PROTECTED[@]}"; do
      keep "$p" && continue
      sh cmd appops set "$p" RUN_IN_BACKGROUND ignore
      printf '%s\tbackground blocked\n' "$p" | tee -a "$LOG"
    done
    for p in "${UNINSTALL[@]}"; do
      keep "$p" && continue
      installed "$p" || continue
      if ! save_apks "$p"; then
        printf '%s\tcould not save its APKs, left installed\n' "$p" | tee -a "$LOG"
        continue
      fi
      printf '%s\t%s (APKs saved)\n' "$p" "$(sh pm uninstall "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    ;;
  restore)
    for p in "${DISABLE[@]}"; do sh pm enable "$p"; done
    for p in "${PROTECTED[@]}"; do sh cmd appops set "$p" RUN_IN_BACKGROUND allow; done
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
      sh settings put global "$k" 1.0; sh settings put system "$k" 1.0
    done
    for dir in "$SAVED"/*/; do
      [[ -d "$dir" ]] || continue
      p=$(basename "$dir")
      installed "$p" && continue
      printf '%s: %s\n' "$p" "$(a install-multiple -r "$dir"*.apk 2>&1 | tail -1)"
    done
    echo "Privacy settings left as-is; toggle them in Settings > Preferences > Privacy Settings."
    echo "Apps uninstalled before their APKs were saved come back from the Appstore."
    ;;
  *) echo "usage: $0 apply|restore <tv-ip>[:port]"; exit 1 ;;
esac
