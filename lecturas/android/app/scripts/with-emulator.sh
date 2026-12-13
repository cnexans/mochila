#!/usr/bin/env bash
# Boots the throwaway test AVD headless on its own port, prepares it, runs a command against it, keeps the evidence and
# always shuts the emulator down (success, failure or interruption).
#
#   with-emulator.sh <emulator> <adb> <avd> <port> <android dir> <artifacts dir> -- <command…>
#
# The command runs with ANDROID_SERIAL=emulator-<port>, so Gradle never touches another device or emulator. Refused when
# that port is already taken (an emulator the user started, or one left behind). Used by `make e2e-android`,
# `make e2e-android-only` and `make perf-android` (mk/android.mk). ANDROID_EMU_GPU picks the emulator's renderer (default
# swiftshader_indirect, the software renderer; perf-android uses host, the Mac's GPU).
#
# One run at a time (review round 6): the whole run holds /private/tmp/lecturas-android.lock (emulator-lock.sh: waits
# for another run, takes over a lock whose holder is gone, releases it on every exit).
set -uo pipefail

emulator="$1"; adb="$2"; avd="$3"; port="$4"; android="$5"; artifacts="$6"
shift 6
[ "${1:-}" = "--" ] && shift
serial="emulator-$port"
scripts="$(cd "$(dirname "$0")" && pwd)"

# One run at a time (emulator-lock.sh): the lock is held from before boot until after shutdown.
. "$scripts/emulator-lock.sh"
trap release_emulator_lock EXIT
trap 'exit 130' INT TERM
acquire_emulator_lock || exit 1

if "$adb" devices | grep -q "^$serial[[:space:]]"; then
	echo "$serial is already running: stop it first ($adb -s $serial emu kill)"
	exit 1
fi

log="$(mktemp -t lecturas-emulator)"
"$emulator" -avd "$avd" -port "$port" -no-window -no-audio -no-snapshot -no-boot-anim -gpu "${ANDROID_EMU_GPU:-swiftshader_indirect}" >"$log" 2>&1 &
emu=$!
cleanup() {
	"$adb" -s "$serial" emu kill >/dev/null 2>&1 || true
	for _ in $(seq 1 30); do kill -0 "$emu" 2>/dev/null || break; sleep 1; done
	kill "$emu" 2>/dev/null || true
	rm -f "$log"
	release_emulator_lock
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "Booting $avd as $serial (headless, gpu ${ANDROID_EMU_GPU:-swiftshader_indirect})…"
booted=""
for _ in $(seq 1 180); do
	if [ "$("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then booted=1; break; fi
	kill -0 "$emu" 2>/dev/null || { cat "$log"; echo "emulator exited"; exit 1; }
	sleep 2
done
[ -n "$booted" ] || { tail -50 "$log"; echo "emulator did not boot"; exit 1; }

"$scripts/prepare-emulator.sh" "$adb" "$serial"
"$adb" -s "$serial" logcat -c >/dev/null 2>&1 || true
status=0
ANDROID_SERIAL="$serial" "$@" || status=$?
"$scripts/save-test-artifacts.sh" "$adb" "$serial" "$android" "$artifacts"
exit "$status"
