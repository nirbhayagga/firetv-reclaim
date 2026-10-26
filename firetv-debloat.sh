#!/usr/bin/env bash
# Debloat a Fire TV device (lists built on a Toshiba 43LF621U19 Fire TV Edition, Fire OS 6.7.1.1;
# packages a device does not have are just skipped).
# Usage: ./firetv-debloat.sh <tv-ip>[:port] apply|restore   (the other order works too)
# Safe to re-run, e.g. after a factory reset or a Fire OS update that undoes things.
# KEEP, REMOVE, ALEXA and ANIMATION_SCALE in firetv.conf adjust it.
set -u
case "${1:-}" in apply|restore) ACTION="$1"; DEV="${2:-}" ;; *) ACTION="${2:-}"; DEV="${1:-}" ;; esac
case "$ACTION" in apply|restore) [[ -n "$DEV" ]] ;; *) false ;; esac || { echo "usage: $0 <tv-ip>[:port] apply|restore"; exit 1; }
. "$(dirname "$0")/lib.sh" "$DEV"

LOG="$DATA/logs/$IP.log"
mkdir -p "$DATA/logs"
sh() { a shell "$@"; }
connect

# Lists built on a Fire OS 6.7 Toshiba TV; Fire OS 7/8 packages cross-checked against the lists in
# dumbtv (github.com/humblemuzzu/dumbtv) and cleanyourtv (github.com/Gathin23/cleanyourtv), both MIT.
# Never listed, because something breaks: com.amazon.imp (black home screen), tv.ime (keyboard),
# device.messaging (Prime Video, boot), aca (voice button), tv.livetv (TV inputs), venezia (Appstore),
# storm.lightning.tutorial (pairing the phone remote).

# Telemetry, logging, experiments
TELEMETRY=(
  com.amazon.logan com.amazon.dp.logger com.amazon.perfcollection com.amazon.perfc
  com.amazon.wirelessmetrics.service com.amazon.ceviche com.amazon.tv.developer.dataservice
  com.amazon.connectivitydiag com.amazon.tv.fw.metrics com.amazon.neo.minerva.logcat
  com.amazon.device.telemetry.emitter com.amazon.client.metrics.api
  com.amazon.ale com.amazon.katoch com.amazon.device_remote_config_sync_service
  com.amazon.wifilocker # uploads saved Wi-Fi passwords to Amazon
)
# Ads, sponsored rows, shopping, and tracking what's watched
ADS=(
  com.amazon.kso.blackbird com.amazon.hybridadidservice com.amazon.privacypassservice com.amazon.sneakpeek
  com.amazon.tv.democontent.provider com.amazon.shoptv.client com.amazon.shoptv.firetv.client
  com.amazon.device.sale.service com.amazon.media.recommendations com.amazon.systemnotices
  com.amazon.tv.website_launcher com.amazon.hedwig
  com.amazon.tv.acr # Automatic Content Recognition: fingerprints what's on screen, HDMI inputs included
)
# Alexa extras, disabled with ALEXA="off" (the core, com.amazon.vizzini, is persistent and comes back at boot)
ALEXA_PKGS=(
  com.amazon.alexa.externalmediaplayer.fireos com.amazon.alexamediaplayer.runtime.ftv
  com.amazon.tv.alexaalerts com.amazon.tv.alexanotifications com.amazon.alexa.datastore.app
  com.amazon.aiondec com.amazon.audiohome com.amazon.ods.kindleconnect com.amazon.aria
)
# Amazon apps: Prime Video (avod, avl.ftv, firebat), Freevee, miniTV, Music, Photos, Silk, Games, Kids,
# Fire OS 8 Ambient (Aerial Views replaces it), tutorials, empty stubs
AMAZON_APPS=(
  com.amazon.avl.ftv com.amazon.avod com.amazon.firebat com.amazon.tv.support com.amazon.imdb.tv.android.app
  com.imdb.livingroom.firetv com.amazon.minitv.android.app com.amazon.bueller.music
  com.amazon.bueller.photos com.amazon.cloud9 com.amazon.gamehub com.amazon.tahoe com.amazon.tv.ftvambient
  com.amazon.tmm.tutorial com.amazon.tv.releasenotes
  com.amazon.dummy.alarmclock com.amazon.dummy.calendar com.amazon.dummy.contacts com.amazon.dummy.gallery
  com.amazon.dummy.music com.amazon.dummy.settings
)
# Forced Fire OS update prompts
OTA=(com.amazon.tv.forcedotaupdater.v2 com.amazon.tv.easyupgrade)
DISABLE=("${TELEMETRY[@]}" "${ADS[@]}" "${AMAZON_APPS[@]}" "${OTA[@]}")
[[ "$ALEXA" == off ]] && DISABLE+=("${ALEXA_PKGS[@]}")
# Fire OS needs these (pairing the phone remote, TV inputs); apply turns them back on if anything
# disabled them. So do packages KEEP or ALEXA=on now exclude, after an earlier run disabled them.
ENABLE=(com.amazon.storm.lightning.tutorial com.amazon.tv.livetv)
for p in "${TELEMETRY[@]}" "${ADS[@]}" "${AMAZON_APPS[@]}" "${OTA[@]}" "${ALEXA_PKGS[@]}"; do keep "$p" && ENABLE+=("$p"); done
[[ "$ALEXA" == off ]] || ENABLE+=("${ALEXA_PKGS[@]}")

# Fire OS refuses to disable these ("protected package"), so they're barred from running in the
# background instead. The last two keep running on Fire OS 8 even when disabled.
PROTECTED=(
  com.amazon.device.crashmanager com.amazon.device.logmanager com.amazon.client.metrics
  com.amazon.device.metrics com.amazon.device.rdmapplication
  com.amazon.adep com.amazon.diode com.fireos.usagestats.proxy com.amazon.ftvads.deeplinking
  com.amazon.tv.csapp com.amazon.device.software.ota com.amazon.device.software.ota.override
  com.amazon.neo.minerva.logcat com.amazon.tv.developer.dataservice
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
# Featured content on Amazon's home: no video or sound autoplay (Fire OS 7+), no pop-up promos (global)
FEATURED=(com.amazon.tv.settings.featured_item_video_enabled=0 com.amazon.tv.settings.featured_item_video_volume=0.0
  heads_up_notifications_enabled=0)

case "$ACTION" in
  apply)
    for kv in "${PRIVACY[@]}"; do sh settings put secure "${kv%%=*}" "${kv#*=}"; done
    for kv in "${FEATURED[@]}"; do sh settings put global "${kv%%=*}" "${kv#*=}"; done
    # Fire OS 8's side menu closes without opening anything unless the animator scale stays at 1.
    sdk=$(run getprop ro.build.version.sdk); animator="$ANIMATION_SCALE"; ((${sdk:-0} >= 28)) && animator=1
    for ns in global system; do
      for k in window_animation_scale transition_animation_scale; do sh settings put "$ns" "$k" "$ANIMATION_SCALE"; done
      sh settings put "$ns" animator_duration_scale "$animator"
    done
    disabled=$'\n'$(run pm list packages -d)$'\n'
    for p in "${ENABLE[@]}"; do
      [[ "$disabled" == *$'\n'"package:$p"$'\n'* ]] || continue
      printf '%s\t%s\n' "$p" "$(sh pm enable "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    for p in "${DISABLE[@]}"; do
      keep "$p" && continue
      printf '%s\t%s\n' "$p" "$(sh pm disable-user --user 0 "$p" 2>&1 | tr -d '\r')" | tee -a "$LOG"
    done
    for p in "${PROTECTED[@]}"; do
      installed "$p" || continue
      if keep "$p"; then  # kept: allowed to run again, in case an earlier run blocked it
        sh cmd appops set "$p" RUN_IN_BACKGROUND allow; sh cmd appops set "$p" RUN_ANY_IN_BACKGROUND allow 2>/dev/null
        continue
      fi
      sh cmd appops set "$p" RUN_IN_BACKGROUND ignore
      sh cmd appops set "$p" RUN_ANY_IN_BACKGROUND ignore 2>/dev/null # Android 9+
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
    run "echo '$REMOVE' > $REMOVE_LIST"
    ;;
  restore)
    for p in "${DISABLE[@]}" "${ALEXA_PKGS[@]}"; do sh pm enable "$p"; done
    for p in "${PROTECTED[@]}"; do
      sh cmd appops set "$p" RUN_IN_BACKGROUND allow; sh cmd appops set "$p" RUN_ANY_IN_BACKGROUND allow 2>/dev/null
    done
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
esac
