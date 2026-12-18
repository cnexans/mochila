#!/bin/bash
# Debug builds for the e2e harness (orchestrator.py): build.sh <app> cli|mac|ipad|android
set -euo pipefail
. "$(dirname "$0")/common.sh"
app=$1; what=$2
dir="$(app_dir "$app")"; title="$(app_title "$app")"
case "$what" in
	cli) cd "$dir" && swift build --product "$app" ;;
	mac) make -C "$dir" ui-build CONFIGURATION=Debug ;;
	ipad)
		make -C "$dir" project
		cd "$dir" && xcodebuild -project "App/$title.xcodeproj" -scheme "${title}Pad" -configuration Debug \
			-derivedDataPath App/.build-pad -destination 'generic/platform=iOS Simulator' build-for-testing ;;
	android)
		cd "$dir/android" && JAVA_HOME="$ANDROID_JAVA_HOME" ANDROID_HOME="$ANDROID_SDK" \
			"$(dirname "$0")/../../scripts/gradle-lock.sh" ./gradlew --console=plain :app:assembleDebug :app:assembleDebugAndroidTest ;;
	*) echo "usage: build.sh <app> cli|mac|ipad|android" >&2; exit 2 ;;
esac
