#!/usr/bin/env bash
# Debloat a Fire TV device (lists built on a Toshiba 43LF621U19 Fire TV Edition, Fire OS 6.7.1.1;
# packages a device does not have are just skipped).
# Usage: ./firetv-debloat.sh apply|restore <tv-ip>[:port]
# Safe to re-run, e.g. after a factory reset or a Fire OS update that undoes things.
set -u

ROOT="$(cd "$(dirname "$0")" && pwd)"
ADB="$ROOT/tools/platform-tools/adb"
TV="${2:?usage: $0 apply|restore <tv-ip>[:port]}"
[[ "$TV" == *:* ]] || TV="$TV:5555"
LOG="$ROOT/logs/${TV%%:*}.log"
mkdir -p "$ROOT/logs"
sh() { "$ADB" -s "$TV" shell "$@"; }
"$ADB" connect "$TV" >/dev/null 2>&1 || true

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

# Third-party apps to uninstall (reinstall from the Appstore if wanted)
UNINSTALL=(com.netflix.ninja com.hbo.hbonow com.starz.starzplay.firetv com.apple.atve.amazon.appletv)

# Privacy settings (secure namespace)
PRIVACY=(
  limit_ad_tracking=1 amz_limit_ad_tracking=1 non_amz_limit_ad_tracking=1
  advertisingIdApp:interestBasedAds:value=0 USAGE_METRICS_UPLOAD_ENABLED=0
  usage_metrics_marketing_enabled=0 settingsApp:appUsageData:value=0
  settingsApp:deviceUsageData:value=0
)
ANIM_SCALE=0

case "${1:-}" in
  apply)
    for kv in "${PRIVACY[@]}"; do sh settings put secure "${kv%%=*}" "${kv#*=}"; done
    for ns in global system; do
      for k in window_animation_scale transition_animation_scale animator_duration_scale; do
        sh settings put "$ns" "$k" "$ANIM_SCALE"
      done
    done
    for p in "${DISABLE[@]}"; do
      printf '%s\t%s\n' "$p" "$(sh pm disable-user --user 0 "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    for p in "${PROTECTED[@]}"; do
      sh cmd appops set "$p" RUN_IN_BACKGROUND ignore
      printf '%s\tbackground blocked\n' "$p" | tee -a "$LOG"
    done
    for p in "${UNINSTALL[@]}"; do
      sh pm path "$p" >/dev/null 2>&1 || continue
      printf '%s\t%s\n' "$p" "$(sh pm uninstall "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    ;;
  restore)
    for p in "${DISABLE[@]}"; do sh pm enable "$p"; done
    for p in "${PROTECTED[@]}"; do sh cmd appops set "$p" RUN_IN_BACKGROUND allow; done
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
      sh settings put global "$k" 1.0; sh settings put system "$k" 1.0
    done
    echo "Privacy settings left as-is; toggle them in Settings > Preferences > Privacy Settings."
    echo "Uninstalled apps (${UNINSTALL[*]}) must be reinstalled from the Appstore."
    ;;
  *) echo "usage: $0 apply|restore <tv-ip>[:port]"; exit 1 ;;
esac
