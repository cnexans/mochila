#!/usr/bin/env bash
# The test emulator's lock (review round 6), sourced by with-emulator.sh: several agents or terminals may want
# emulator-5586 at once, so a whole run — boot to shutdown — holds the lock directory LECTURAS_ANDROID_LOCK (default
# /private/tmp/lecturas-android.lock). Its `owner` file names the holder: its pid and that process's start time. A lock
# whose holder is gone (killed, crashed, the Mac rebooted, or its pid now belongs to another process) is stale and taken
# over. Waiting is bounded by LECTURAS_ANDROID_LOCK_WAIT seconds (default 5400). Tested by test-emulator-lock.sh.
#
#   . emulator-lock.sh; acquire_emulator_lock || exit 1; …; release_emulator_lock

emulator_lock="${LECTURAS_ANDROID_LOCK:-/private/tmp/lecturas-android.lock}"
emulator_lock_wait="${LECTURAS_ANDROID_LOCK_WAIT:-5400}"

_lock_started_of() { ps -p "$1" -o lstart= 2>/dev/null | sed 's/^ *//; s/ *$//'; }
_lock_me="$$ $(_lock_started_of $$)"
_lock_holder() { cat "$emulator_lock/owner" 2>/dev/null || true; }

# True when the lock exists and its holder no longer runs. A lock without an owner file is stale only after 30 s (its
# holder may be between mkdir and writing the file).
_lock_is_stale() {
	local owner="$1" pid since made
	[ -d "$emulator_lock" ] || return 1
	if [ -z "$owner" ]; then
		made="$(stat -f %m "$emulator_lock" 2>/dev/null || stat -c %Y "$emulator_lock" 2>/dev/null)" || return 1
		[ -n "$made" ] && [ $(($(date +%s) - made)) -gt 30 ]
		return
	fi
	pid="${owner%% *}"
	since="${owner#* }"
	case "$pid" in '' | *[!0-9]*) return 0 ;; esac
	kill -0 "$pid" 2>/dev/null || return 0
	[ "$(_lock_started_of "$pid")" != "$since" ]
}

acquire_emulator_lock() {
	local waited=0 owner
	until mkdir "$emulator_lock" 2>/dev/null; do
		owner="$(_lock_holder)"
		if _lock_is_stale "$owner"; then
			# Removed only if nobody took it over meanwhile (the owner read is still the one judged stale).
			if [ "$(_lock_holder)" = "$owner" ]; then
				echo "Taking over a stale emulator lock ($emulator_lock, holder was: ${owner:-unknown})"
				rm -rf "$emulator_lock"
			fi
			continue
		fi
		if [ "$waited" -ge "$emulator_lock_wait" ]; then
			echo "The test emulator is still in use after ${emulator_lock_wait}s (lock $emulator_lock, holder pid ${owner%% *}): giving up"
			return 1
		fi
		if [ $((waited % 300)) -eq 0 ]; then
			echo "Waiting for the test emulator (lock $emulator_lock held by pid ${owner%% *})…"
		fi
		sleep "${LECTURAS_ANDROID_LOCK_POLL:-5}"
		waited=$((waited + ${LECTURAS_ANDROID_LOCK_POLL:-5}))
	done
	echo "$_lock_me" >"$emulator_lock/owner"
}

# Releases the lock if this process holds it (safe to call more than once, or without holding it).
release_emulator_lock() {
	if [ "$(_lock_holder)" = "$_lock_me" ]; then rm -rf "$emulator_lock"; fi
	return 0
}
