#!/usr/bin/env bash
# Brings a set-up device in line with APPS and REMOVE after they change: installs missing APPS,
# uninstalls apps taken out of APPS, uninstalls REMOVE apps (their APKs saved first) and puts back
# apps taken out of REMOVE. The watchdog runs it when they change, e.g. from the phone page's Settings.
# Usage: ./apps.sh <device-ip>[:port]
set -euo pipefail
. "$(dirname "$0")/lib.sh" "${1:?usage: $0 <device-ip>[:port]}"
connect
listed() { [[ " $1 " == *" $2 "* ]]; } # <list> <name>
home=$(app_package "${HOME_APP:-}")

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
