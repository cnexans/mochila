#!/bin/bash
# Shared by the e2e drivers (sourced). App layout: <repo>/<app>/App/<Title>.xcodeproj, <repo>/<app>/android.
E2E="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$E2E/../.." && pwd)"
ANDROID_SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ANDROID_JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
ADB="$ANDROID_SDK/platform-tools/adb"
EMULATOR="$ANDROID_SDK/emulator/emulator"

app_title() { case "$1" in libreta) echo Libreta ;; lienzo) echo Lienzo ;; *) echo "unknown app $1" >&2; exit 2 ;; esac; }
app_dir() { echo "$REPO/$1"; }
android_package() { echo "dev.$1.app"; }

# The user's own emulator (lecturas_e2e) runs as emulator-5554: never touched.
refuse_forbidden() { case "$1" in emulator-5554 | 5554) echo "refusing to touch $1 (the user's emulator)" >&2; exit 3 ;; esac; }
