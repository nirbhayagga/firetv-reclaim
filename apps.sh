#!/usr/bin/env bash
# Brings a set-up device in line with APPS and REMOVE after they change: installs missing APPS,
# uninstalls apps taken out of APPS, uninstalls REMOVE apps (their APKs saved first) and puts back
# apps taken out of REMOVE. The watchdog runs it when they change, e.g. from the phone page's Settings.
# Exits 1 if an APPS app still isn't installed at the end, so the watchdog tries again later.
# With update, it installs the newest release of each APPS app that has one.
# Usage: ./apps.sh <device-ip>[:port] [update]
set -euo pipefail
. "$(dirname "$0")/lib.sh" "${1:?usage: $0 <device-ip>[:port] [update]}"
connect
listed() { [[ " $1 " == *" $2 "* ]]; } # <list> <name>
home=$(app_package "${HOME_APP:-}")

if [[ "${2:-}" == update ]]; then
  updatable=()
  for n in $APPS; do
    case "$(app_field "$n" 3)" in github:*|kodi|vlc) updatable+=("$n") ;; esac
  done
  (( ${#updatable[@]} )) || { echo "no apps to update"; exit 0; }
  install_apps -changed "${updatable[@]}"
  exit
fi

missing=()
for n in $APPS; do installed "$(app_package "$n")" || missing+=("$n"); done
if (( ${#missing[@]} )); then
  install_apps "${missing[@]}" || echo "Couldn't install ${missing[*]}"
fi
# Without a list from an earlier run, nothing counts as taken out.
before=$(run "cat $APPS_LIST 2>/dev/null || echo '$APPS'")
for n in $before; do
  listed "$APPS" "$n" && continue
  p=$(app_package "$n")
  if [[ "$p" == "$home" ]]; then echo "$n: left installed, it's the home app"; continue; fi
  installed "$p" && echo "$n: $(run pm uninstall "$p")"
done
run "echo '$APPS' > $APPS_LIST"

for n in $REMOVE; do
  p=$(app_package "$n")
  keep "$p" && continue
  installed "$p" || continue
  if save_apks "$p"; then echo "$n: $(run pm uninstall "$p") (APKs saved)"
  else echo "$n: couldn't save its APKs, left installed"; fi
done
before=$(run "cat $REMOVE_LIST 2>/dev/null || echo '$REMOVE'")
for n in $before; do
  listed "$REMOVE" "$n" && continue
  p=$(app_package "$n")
  installed "$p" && continue
  if [[ -n "$(ls "$SAVED/$p"/*.apk 2>/dev/null)" ]]; then
    echo "$n: $(a install-multiple -r "$SAVED/$p"/*.apk 2>&1 | tail -1)"
  else  # removed from another computer, whose backup has the APKs
    run "am start -a android.intent.action.VIEW -d 'amzn://apps/android?p=$p'" >/dev/null
    echo "$n: no saved copy here, opened its Appstore page on the screen"
  fi
done
run "echo '$REMOVE' > $REMOVE_LIST"

# Apps that need a newer Android are skipped on purpose; anything else still missing is a failure.
failed=()
sdk=$(run getprop ro.build.version.sdk)
for n in "${missing[@]+"${missing[@]}"}"; do
  min=$(app_option "$n" sdk)
  [[ -n "$min" ]] && (( min > ${sdk:-0} )) && continue
  installed "$(app_package "$n")" || failed+=("$n")
done
if (( ${#failed[@]} )); then echo "Still not installed: ${failed[*]}"; exit 1; fi
