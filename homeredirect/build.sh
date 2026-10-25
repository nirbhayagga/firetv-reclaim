#!/usr/bin/env bash
# Builds homeredirect.dex. Needs a JDK (javac, or a java with the jdk.compiler module);
# fetches the Android 7.1 SDK jar and d8 from Google into ../tools on first run.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="$HERE/../tools"
AJ="$TOOLS/android-7.1.1/android.jar"
D8="$TOOLS/android-14/lib/d8.jar"
mkdir -p "$TOOLS"

fetch() { # <zip url> <path inside zip>
  local zip="$TOOLS/$(basename "$1")"
  curl -fsSL -o "$zip" "$1"
  unzip -q -o "$zip" "$2" -d "$TOOLS"
  rm -f "$zip"
}
[[ -f "$AJ" ]] || fetch https://dl.google.com/android/repository/platform-25_r03.zip 'android-7.1.1/android.jar'
[[ -f "$D8" ]] || fetch https://dl.google.com/android/repository/build-tools_r34-linux.zip 'android-14/lib/d8.jar'

if command -v javac >/dev/null; then JAVAC=(javac); else JAVAC=(java -m jdk.compiler/com.sun.tools.javac.Main); fi
B="$HERE/build"
rm -rf "$B" && mkdir -p "$B"
# Target 8 against android.jar; the stubs stand in for hidden framework classes and stay out of the dex.
"${JAVAC[@]}" -source 8 -target 8 -bootclasspath "$AJ" -nowarn -d "$B/stubs" $(find "$HERE/stubs" -name '*.java') 2>&1 | grep -vE '^warning|^[0-9]+ warning' || true
"${JAVAC[@]}" -source 8 -target 8 -bootclasspath "$AJ" -cp "$B/stubs" -nowarn -d "$B/classes" "$HERE/src/HomeRedirect.java" 2>&1 | grep -vE '^warning|^[0-9]+ warning|^Note' || true
java -cp "$D8" com.android.tools.r8.D8 --release --min-api 25 --lib "$AJ" --classpath "$B/stubs" --output "$B" "$B"/classes/*.class
mv "$B/classes.dex" "$HERE/homeredirect.dex"
echo "built $HERE/homeredirect.dex ($(stat -c %s "$HERE/homeredirect.dex") bytes)"
