#!/bin/bash
# Compiles the hotspot helper to a dex jar: hotspot/build/tandem-hotspot.jar
set -euo pipefail
cd "$(dirname "$0")"
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
jar="$sdk/platforms/android-37.0/android.jar"
d8="$(ls -d "$sdk"/build-tools/* | sort -V | tail -1)/d8"
rm -rf build && mkdir -p build/classes
javac -source 17 -target 17 -cp "$jar" -d build/classes src/TandemHotspot.java 2>&1 | grep -v "warning" || true
"$d8" --min-api 31 --lib "$jar" --output build build/classes/*.class
(cd build && zip -q tandem-hotspot.jar classes.dex)
echo "built hotspot/build/tandem-hotspot.jar"
