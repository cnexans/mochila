#!/bin/bash
# The iPad simulator side of the e2e harness (simulators share this Mac's network: real Bonjour, and the step test
# reads the host exchange directory directly).
#
#   ios_sim.sh boot <app> "<simulator name>"                       boot it (150 s + 240 s alarms) and terminate leftovers
#   ios_sim.sh --sim "<name>" session <app> <exchange> <log dir>   runs <Title>PadUITests/SyncE2ESteps/test_session
#   ios_sim.sh --sim "<name>" stop    <app> <exchange> <log dir>   stops the log capture, terminates the app
set -uo pipefail
. "$(dirname "$0")/common.sh"
sim=""
if [ "${1:-}" = "--sim" ]; then sim=$2; shift 2; fi
cmd=$1; app=$2

udid() {
	local id
	id="$(xcrun simctl list devices available | grep -F "    $1 (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
	[ -n "$id" ] || { echo "ios_sim: no available simulator named '$1'" >&2; exit 3; }
	echo "$id"
}

title="$(app_title "$app")"; dir="$(app_dir "$app")"
case "$cmd" in
	boot)
		name=$3; id="$(udid "$name")"
		xcrun simctl list devices | grep -F "($id)" | grep -q Booted || perl -e 'alarm 150; exec @ARGV' xcrun simctl boot "$id" 2>/dev/null || true
		perl -e 'alarm 240; exec @ARGV' xcrun simctl bootstatus "$id" -b > /dev/null || { echo "ios_sim: '$name' did not boot" >&2; exit 4; }
		for b in "dev.$app.${title}PadUITests.xctrunner" "dev.$app.${title}Pad"; do xcrun simctl terminate "$id" "$b" >/dev/null 2>&1 || true; done
		echo "booted $name ($id)"
		;;
	session)
		xchg=$3; logs=$4; id="$(udid "$sim")"; mkdir -p "$logs"
		xcrun simctl spawn "$id" log stream --style compact --level info \
			--predicate "process == \"${title}Pad\" OR subsystem BEGINSWITH \"dev.mochila\"" > "$logs/device.log" 2>&1 &
		echo $! > "$xchg/logstream.pid"
		rm -rf "$logs/session.xcresult"
		cd "$dir" && TEST_RUNNER_MOCHILA_E2E_DIR="$xchg" xcodebuild test-without-building \
			-project "App/$title.xcodeproj" -scheme "${title}Pad" -configuration Debug -derivedDataPath App/.build-pad \
			-destination "id=$id" -parallel-testing-enabled NO \
			-only-testing:"${title}PadUITests/SyncE2ESteps/test_session" -resultBundlePath "$logs/session.xcresult"
		;;
	stop)
		xchg=$3; logs=$4; id="$(udid "$sim")"
		stop_log_stream "$xchg" "$logs"
		xcrun simctl terminate "$id" "dev.$app.${title}Pad" >/dev/null 2>&1 || true
		true
		;;
	*) echo "usage: ios_sim.sh boot <app> <name> | --sim <name> session|stop <app> <exchange> <log dir>" >&2; exit 2 ;;
esac
