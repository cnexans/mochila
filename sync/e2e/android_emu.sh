#!/bin/bash
# The Android emulator side of the e2e harness. The orchestrator holds the emulator lock (/private/tmp/<app>-android.lock)
# for the whole run. Libreta uses libreta_e2e on 5584 (+ 5590), Lienzo lienzo_e2e on 5580
# (+ 5582); with two instances both run -read-only (the emulator refuses a second writable one). emulator-5554 is never touched.
#
#   android_emu.sh boot    <app> <avd> <port> writable|read-only   boot headless, prepare (animations off, awake)
#   android_emu.sh install <app> <serial>                           install the debug app and its androidTest APK
#   android_emu.sh session <app> <serial> <log dir>                 run SyncE2ESteps#session until «quit»
#   android_emu.sh stop    <app> <serial> <log dir>                 (nothing to stop: the instrumentation ends on «quit»)
#   android_emu.sh kill    <app> <serial>                           shut the emulator down
set -uo pipefail
. "$(dirname "$0")/common.sh"
cmd=$1; app=$2
pkg="$(android_package "$app")"
case "$cmd" in
	boot)
		avd=$3; port=$4; mode=$5; serial="emulator-$port"
		refuse_forbidden "$port"
		if "$ADB" devices | grep -q "^$serial[[:space:]]"; then
			echo "$serial is already running: stop it first ($ADB -s $serial emu kill)" >&2; exit 1
		fi
		# ${extra[@]+…}: macOS /bin/bash 3.2 treats an empty array as unbound under `set -u`.
		extra=(); [ "$mode" = read-only ] && extra=(-read-only)
		# Not nohup: without a console session (an agent, launchd, the orchestrator) it exits with «can't detach from
		# console» and never starts the emulator. Ignoring SIGHUP in a subshell (inherited across exec) does the same job.
		emu_log="/private/tmp/mochila-e2e-emulator-$port.log"
		( trap '' HUP; exec "$EMULATOR" -avd "$avd" -port "$port" ${extra[@]+"${extra[@]}"} -no-window -no-audio -no-snapshot \
			-no-boot-anim -gpu "${ANDROID_EMU_GPU:-swiftshader_indirect}" ) < /dev/null > "$emu_log" 2>&1 &
		emu_pid=$!
		booted() { [ "$("$ADB" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; }
		for _ in $(seq 1 240); do
			booted && break
			# The emulator process is gone and the device never booted: report it now instead of polling for 8 minutes.
			kill -0 "$emu_pid" 2>/dev/null || { booted && break; tail -30 "$emu_log" >&2; echo "$serial: the emulator exited before booting" >&2; exit 1; }
			sleep 2
		done
		booted || { tail -30 "$emu_log" >&2; echo "$serial did not boot" >&2; exit 1; }
		sh() { "$ADB" -s "$serial" shell "$@" 2>/dev/null | tr -d '\r'; }
		for _ in $(seq 1 90); do [ "$(sh getprop init.svc.bootanim)" = stopped ] && sh pm path android | grep -q package: && break; sleep 1; done
		for s in window_animation_scale transition_animation_scale animator_duration_scale; do sh settings put global "$s" 0; done
		sh settings put global hide_error_dialogs 1
		sh settings put system screen_off_timeout 1800000
		sh svc power stayon true
		sh input keyevent KEYCODE_WAKEUP; sh wm dismiss-keyguard
		echo "booted $avd as $serial ($mode)"
		;;
	install)
		serial=$3; refuse_forbidden "$serial"
		out="$(app_dir "$app")/android/app/build/outputs/apk"
		# Uninstall first, never `install -r` over an old copy: both instances boot -read-only from the same AVD
		# userdata, and a kept install keeps its AndroidKeyStore key, so the two emulators would present one sync
		# identity (one pin) and never sync. Uninstalling removes the app's data and its keystore aliases.
		"$ADB" -s "$serial" uninstall "$pkg.test" > /dev/null 2>&1 || true
		"$ADB" -s "$serial" uninstall "$pkg" > /dev/null 2>&1 || true
		"$ADB" -s "$serial" install -t "$out/debug/app-debug.apk" &&
			"$ADB" -s "$serial" install -t "$out/androidTest/debug/app-debug-androidTest.apk"
		;;
	session)
		serial=$3; logs=$4; refuse_forbidden "$serial"; mkdir -p "$logs"
		"$ADB" -s "$serial" shell am instrument -w -r -e class "$pkg.SyncE2ESteps#session" -e mochilaE2E 1 \
			"$pkg.test/androidx.test.runner.AndroidJUnitRunner"
		;;
	stop) true ;;
	kill)
		serial=$3; refuse_forbidden "$serial"
		"$ADB" -s "$serial" emu kill > /dev/null 2>&1 || true
		;;
	*) echo "usage: see the header of $0" >&2; exit 2 ;;
esac
