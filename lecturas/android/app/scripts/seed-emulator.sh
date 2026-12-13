#!/usr/bin/env bash
# Run by `make seed-wst-android` inside with-emulator.sh (ANDROID_SERIAL set, the lock held): installs the debug APK,
# copies a Lecturas library built on the Mac (a seed-wst subset in a temporary LECTURAS_HOME) into the app's
# files/lecturas, launches the app and saves screenshots of the library (Focus, grid) and of a book open.
#
#   seed-emulator.sh <adb> <library dir> <screenshots dir>
set -euo pipefail
adb_bin="$1"; lib="$2"; out="$3"
adb() { "$adb_bin" -s "${ANDROID_SERIAL:?}" "$@"; }
pkg=dev.lecturas.app
here="$(cd "$(dirname "$0")" && pwd)"
apk="$here/../build/outputs/apk/debug/app-debug.apk"
[ -f "$lib/lecturas.db" ] || { echo "no Lecturas library at $lib" >&2; exit 1; }
rm -rf "$lib/tmp"
mkdir -p "$out"
adb install -r -t "$apk" >/dev/null
adb shell am force-stop $pkg
tmp=/data/local/tmp/lecturas-seed
adb shell rm -rf "$tmp"
adb push "$lib" "$tmp" >/dev/null
adb shell chmod -R a+rX "$tmp"
adb shell "run-as $pkg sh -c 'rm -rf files/lecturas && mkdir -p files && cp -R $tmp files/lecturas'"
adb shell rm -rf "$tmp"
books="$(adb shell "run-as $pkg sh -c 'ls files/lecturas'" | tr -d '\r' | tr '\n' ' ')"
echo "seeded files/lecturas: $books"
shot() { sleep "${2:-4}"; adb exec-out screencap -p >"$out/$1.png"; echo "screenshot: $out/$1.png"; }
adb shell am start -W -n $pkg/.MainActivity >/dev/null
shot 1-library 12
# Swipe the Focus carousel twice.
read -r w h < <(adb shell wm size | sed -n 's/.*: \([0-9]*\)x\([0-9]*\).*/\1 \2/p' | tail -1)
adb shell input swipe $((w * 7 / 10)) $((h * 45 / 100)) $((w * 3 / 10)) $((h * 45 / 100)) 250
adb shell input swipe $((w * 7 / 10)) $((h * 45 / 100)) $((w * 3 / 10)) $((h * 45 / 100)) 250
shot 2-focus-swiped 3
adb shell input keyevent KEYCODE_BACK || true
adb logcat -d -v brief '*:E' | grep -i lecturas | tail -20 || true
