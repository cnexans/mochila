#!/usr/bin/env bash
# Puts a freshly (cold) booted test emulator in the state the instrumented tests need, and waits until it is quiet.
#
#   prepare-emulator.sh <adb> <serial>
#
# Only ever run against the throwaway AVD of `make e2e-android` (emulator-5584): it changes global settings.
# Why: on a cold boot the system keeps working for a while after sys.boot_completed (boot animation, launcher, package
# optimization, System UI), and a window that is not the app's (a system dialog, the shade, the keyguard) can take the
# injected touches of the first tests (docs/ANDROID_NOTES.md "Tests", flakiness of review round 1). The tests also
# prove delivery themselves before injecting (androidTest DeviceState.ensureInputReaches).
set -euo pipefail

adb="$1"
serial="$2"
sh() { "$adb" -s "$serial" shell "$@" 2>/dev/null | tr -d '\r'; }

# 1. Boot finished for real: boot animation stopped and the package manager answers.
for _ in $(seq 1 90); do
	[ "$(sh getprop init.svc.bootanim)" = "stopped" ] && sh pm path android | grep -q package: && break
	sleep 1
done

# 2. Nothing animates, nothing sleeps, nothing pops up.
for s in window_animation_scale transition_animation_scale animator_duration_scale; do sh settings put global "$s" 0; done
# «X isn't responding» dialogs of the system are not shown (a slow cold boot often triggers one for System UI, and it
# takes every touch until answered). Read by the system at configuration changes, so it also covers later boots.
sh settings put global hide_error_dialogs 1
sh settings put secure immersive_mode_confirmations confirmed
sh settings put system screen_off_timeout 1800000
sh svc power stayon true
# Portrait, phone size: an earlier run stopped mid-test must not leave a rotation or a large-screen override behind.
sh settings put system accelerometer_rotation 0
sh settings put system user_rotation 0
sh wm size reset
sh wm density reset
sh input keyevent KEYCODE_WAKEUP
sh wm dismiss-keyguard
sh am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS >/dev/null
sh cmd statusbar collapse

# 3. Quiet: a focused window that is not a system dialog, and the 1-minute load below the core count (the cold boot's
#    package optimization and indexing are done), at most 120 s.
cores="$(sh nproc || echo 4)"
[[ "$cores" =~ ^[0-9]+$ ]] || cores=4
start=$SECONDS
while (( SECONDS - start < 120 )); do
	focus="$(sh dumpsys window | grep -m1 'mCurrentFocus=' || true)"
	load="$(sh cat /proc/loadavg | cut -d' ' -f1)"
	if [[ "$focus" != *"=null"* && "$focus" != *"Application Not Responding"* && "$focus" != *"Error"* ]] &&
		awk -v l="${load:-99}" -v c="$cores" 'BEGIN { exit !(l < c) }'; then
		break
	fi
	sleep 3
done
echo "emulator ready after $((SECONDS - start)) s (load ${load:-?} on $cores cores; ${focus:-no focus})" | sed 's/  */ /g'
