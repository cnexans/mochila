#!/usr/bin/env bash
# Tests emulator-lock.sh (run by `make android`; no emulator needed): one holder at a time, a second run waits for the
# first, stale locks (dead pid, reused pid, no owner file) are taken over, a fresh lock without owner is respected,
# waiting gives up after LECTURAS_ANDROID_LOCK_WAIT, and only the holder releases.
set -uo pipefail
scripts="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d -t lecturas-lock-test)"
trap 'rm -rf "$tmp"' EXIT
export tmp
export LECTURAS_ANDROID_LOCK="$tmp/lock" LECTURAS_ANDROID_LOCK_POLL=1
failures=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi; }
run() { bash -c '. "$1/emulator-lock.sh"; trap release_emulator_lock EXIT; acquire_emulator_lock || exit 1; shift; eval "$*"' _ "$scripts" "$@"; }

# 1. Acquire and release.
run 'test -f "$emulator_lock/owner" && echo held' >"$tmp/out1" 2>&1
check "a run holds the lock" 'grep -q held "$tmp/out1"'
check "the lock is released on exit" '[ ! -e "$tmp/lock" ]'

# 2. A second run waits for the first.
run 'echo "first start $(date +%s)" >>"$tmp/order"; sleep 3; echo "first end $(date +%s)" >>"$tmp/order"' >/dev/null 2>&1 &
first=$!
sleep 1
run 'echo "second start $(date +%s)" >>"$tmp/order"' >"$tmp/out2" 2>&1
wait "$first"
check "the second run waited for the first" '[ "$(cut -d" " -f1-2 "$tmp/order" | tr "\n" ,)" = "first start,first end,second start," ]'
check "the waiting run said so" 'grep -q "Waiting for the test emulator" "$tmp/out2"'

# 3. Stale: a dead pid.
sleep 0 & dead=$!; wait "$dead"
mkdir "$tmp/lock" && echo "$dead Thu Jan  1 00:00:00 2026" >"$tmp/lock/owner"
run 'echo took' >"$tmp/out3" 2>&1
check "a dead holder's lock is taken over" 'grep -q took "$tmp/out3" && grep -q "stale" "$tmp/out3"'

# 4. Stale: the pid lives but belongs to a process started at another time (pid reuse).
mkdir "$tmp/lock" && echo "$$ Thu Jan  1 00:00:00 2026" >"$tmp/lock/owner"
run 'echo took' >"$tmp/out4" 2>&1
check "a reused pid's lock is taken over" 'grep -q took "$tmp/out4"'

# 5. Stale: no owner file, older than 30 s; a fresh one is respected (and waiting gives up).
mkdir "$tmp/lock" && touch -t "$(date -v-2M +%Y%m%d%H%M.%S 2>/dev/null || date -d '-2 min' +%Y%m%d%H%M.%S)" "$tmp/lock"
run 'echo took' >"$tmp/out5" 2>&1
check "an old lock without owner is taken over" 'grep -q took "$tmp/out5"'
mkdir "$tmp/lock"
LECTURAS_ANDROID_LOCK_WAIT=2 run 'echo took' >"$tmp/out6" 2>&1
status=$?
check "a fresh lock without owner is respected" '! grep -q took "$tmp/out6" && [ $status -ne 0 ]'
check "waiting gives up with a message" 'grep -q "giving up" "$tmp/out6"'
check "giving up leaves the other holder's lock" '[ -d "$tmp/lock" ]'
rmdir "$tmp/lock"

# 6. A live holder (this shell) is respected, and only the holder releases.
mkdir "$tmp/lock" && echo "$$ $(ps -p $$ -o lstart= | sed 's/^ *//; s/ *$//')" >"$tmp/lock/owner"
LECTURAS_ANDROID_LOCK_WAIT=2 run 'echo took' >"$tmp/out7" 2>&1
check "a live holder's lock is respected" '! grep -q took "$tmp/out7" && [ -f "$tmp/lock/owner" ]'
bash -c '. "$1/emulator-lock.sh"; release_emulator_lock' _ "$scripts"
check "someone else's release leaves the lock" '[ -f "$tmp/lock/owner" ]'
rm -rf "$tmp/lock"

[ "$failures" -eq 0 ] && echo "emulator lock: OK" || { echo "emulator lock: $failures failure(s)"; exit 1; }
