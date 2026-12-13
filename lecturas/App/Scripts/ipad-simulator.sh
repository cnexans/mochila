#!/bin/bash
# The iPad simulator of `make e2e-ipad` (docs/APP_NOTES.md "iPad tests"). Simulator only: never a physical device.
#
#   ipad-simulator.sh udid    "<name>"   print the UDID of the available simulator called <name>
#   ipad-simulator.sh prepare "<name>"   boot it if needed and leave no Lecturas app or test runner from an earlier
#                                        run: they are terminated, and when a runner process is left over (for
#                                        example suspended, waiting for a debugger) the simulator is rebooted
#   ipad-simulator.sh reboot  "<name>"   shut it down and boot it again (waits until it has booted, 180 s at most)
set -eu

cmd="${1:-}"
name="${2:-}"
[ -n "$cmd" ] && [ -n "$name" ] || { echo "usage: $0 udid|prepare|reboot <simulator name>" >&2; exit 2; }

RUNNER_PROCESS="LecturasPadUITests-Runner"
BUNDLES="dev.lecturas.LecturasPadUITests.xctrunner dev.lecturas.Lecturas"

udid() {
	local id
	id="$(xcrun simctl list devices available | grep -F "    $name (" | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
	[ -n "$id" ] || { echo "ipad-simulator: no available simulator named '$name'" >&2; exit 3; }
	echo "$id"
}

state() { xcrun simctl list devices | grep -F "($1)" | head -1 | sed -E 's/.*\((Booted|Shutdown|Shutting Down|Booting)\).*/\1/'; }

boot() {
	local id="$1"
	[ "$(state "$id")" = "Booted" ] || xcrun simctl boot "$id" 2> /dev/null || true
	# bootstatus can wait forever on a wedged simulator: bounded.
	perl -e 'alarm 180; exec @ARGV' xcrun simctl bootstatus "$id" -b > /dev/null || {
		echo "ipad-simulator: '$name' did not finish booting in 180 s" >&2; exit 4; }
}

stale_runners() { pgrep -f "$RUNNER_PROCESS" 2> /dev/null || true; }

case "$cmd" in
	udid) udid ;;
	prepare)
		id="$(udid)"
		boot "$id"
		for b in $BUNDLES; do xcrun simctl terminate "$id" "$b" > /dev/null 2>&1 || true; done
		# The software keyboard's one-time introductions animate until dismissed, which keeps XCUITest waiting for
		# the app to idle: mark them as shown.
		xcrun simctl spawn "$id" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true > /dev/null 2>&1 || true
		xcrun simctl spawn "$id" defaults write com.apple.keyboard.preferences DidShowGestureKeyboardIntroduction -bool true > /dev/null 2>&1 || true
		left="$(stale_runners)"
		if [ -n "$left" ]; then
			echo "ipad-simulator: a test runner from an earlier run is still there (pids: $(echo $left)); rebooting '$name'"
			kill -KILL $left 2> /dev/null || true
			xcrun simctl shutdown "$id" > /dev/null 2>&1 || true
			boot "$id"
		fi
		;;
	reboot)
		id="$(udid)"
		left="$(stale_runners)"
		[ -z "$left" ] || kill -KILL $left 2> /dev/null || true
		xcrun simctl shutdown "$id" > /dev/null 2>&1 || true
		boot "$id"
		;;
	*) echo "usage: $0 udid|prepare|reboot <simulator name>" >&2; exit 2 ;;
esac
