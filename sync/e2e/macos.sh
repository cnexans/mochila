#!/bin/bash
# The macOS app side of the e2e harness. The step test (<Title>UITests/SyncE2ESteps/test_session) runs the app on the
# throwaway library of the exchange directory and executes the orchestrator's steps (README.md «Step protocol»).
#
#   macos.sh session <app> <exchange dir> <log dir>   runs the step test until the orchestrator sends «quit»
#   macos.sh stop    <app> <exchange dir> <log dir>   stops the log capture
#
# The XCUITest takes control of the mouse and keyboard: the orchestrator holds the GUI lock /private/tmp/lienzo-ui.lock.
set -uo pipefail
. "$(dirname "$0")/common.sh"
cmd=$1; app=$2; xchg=$3; logs=$4
dir="$(app_dir "$app")"; title="$(app_title "$app")"
mkdir -p "$logs"
case "$cmd" in
	session)
		# Device log: the app's own messages and the sync subsystem.
		/usr/bin/log stream --style compact --level debug \
			--predicate "process == \"$title\" OR subsystem BEGINSWITH \"dev.mochila\"" > "$logs/device.log" 2>&1 &
		echo $! > "$xchg/logstream.pid"
		rm -rf "$logs/session.xcresult"
		cd "$dir" && TEST_RUNNER_MOCHILA_E2E_DIR="$xchg" xcodebuild test-without-building \
			-project "App/$title.xcodeproj" -scheme "$title" -configuration Debug -derivedDataPath App/.build \
			-destination 'platform=macOS' -only-testing:"${title}UITests/SyncE2ESteps/test_session" \
			-resultBundlePath "$logs/session.xcresult"
		;;
	stop)
		[ -f "$xchg/logstream.pid" ] && kill "$(cat "$xchg/logstream.pid")" 2>/dev/null
		true
		;;
	*) echo "usage: macos.sh session|stop <app> <exchange dir> <log dir>" >&2; exit 2 ;;
esac
