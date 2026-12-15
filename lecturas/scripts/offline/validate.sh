#!/bin/bash
# Run locally on the development Mac. Private books never enter CI.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 scripts/offline/generate.py --check
LECTURAS_BENCH=1 scripts/review-step.sh core
make app-test
make android
sdk=${ANDROID_HOME:-"$HOME/Library/Android/sdk"}
aapt=$(find "$sdk/build-tools" -name aapt -type f | sort | tail -1)
permissions=$("$aapt" dump permissions android/app/build/outputs/apk/debug/app-debug.apk)
if grep -q 'android.permission.INTERNET' <<<"$permissions"; then
    echo 'Unexpected network permission in the APK' >&2
    exit 1
fi
xcodebuild -project App/Lecturas.xcodeproj -scheme LecturasPad \
  -destination "platform=iOS Simulator,name=${IPAD_SIM:-iPad Air 11-inch (M3)}" \
  -parallel-testing-enabled NO -only-testing:LecturasPadTests/OfflineRecognitionTests test
make e2e-android-only ANDROID_TEST_CLASS=dev.lecturas.app.OfflineRecognitionTest
