#!/bin/sh
# gradle-lock.sh <command> [args...]
#
# Runs one Gradle command at a time per checkout. sync/android is an included build of libreta/android and
# lienzo/android (and lecturas/android through libreta), so two Gradle runs in the same tree write the same
# build/test-results at once and fail falsely («Could not write XML test results», a 0-byte XML). Every Gradle recipe
# of the makefiles and sync/e2e/build.sh goes through this lock, in the style of the GUI lock
# (/private/tmp/lienzo-ui.lock): a `mkdir` lock with an owner file «<pid> <date>», taken over when that process is gone.
#
# The lock is per checkout (a hash of this repository's path), so separate worktrees still build in parallel. It is
# re-entrant: a command that already holds it (MOCHILA_GRADLE_LOCK_HELD) runs directly.
#   MOCHILA_GRADLE_LOCK       lock directory (default /private/tmp/mochila-gradle-<hash>.lock)
#   MOCHILA_GRADLE_LOCK_WAIT  seconds to wait before giving up with status 75 (default 3600)
set -eu
[ $# -gt 0 ] || { echo "usage: gradle-lock.sh <command> [args...]" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd -P)
lock=${MOCHILA_GRADLE_LOCK:-/private/tmp/mochila-gradle-$(printf %s "$root" | cksum | cut -d' ' -f1).lock}
if [ "${MOCHILA_GRADLE_LOCK_HELD:-}" = "$lock" ]; then
	exec "$@"
fi
wait=${MOCHILA_GRADLE_LOCK_WAIT:-3600}
start=$(date +%s)
said=
while ! mkdir "$lock" 2>/dev/null; do
	owner=$(cat "$lock/owner" 2>/dev/null || true)
	pid=${owner%% *}
	if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
		echo "gradle-lock: taking over $lock from a finished run ($owner)" >&2
		rm -rf "$lock"
		continue
	fi
	# A lock without an owner for over a minute was left by a run killed between mkdir and writing its owner.
	if [ -z "$owner" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
		rm -rf "$lock"
		continue
	fi
	if [ -z "$said" ]; then
		echo "gradle-lock: another Gradle run holds $lock (${owner:-starting}); waiting" >&2
		said=1
	fi
	if [ $(( $(date +%s) - start )) -ge "$wait" ]; then
		echo "gradle-lock: gave up after ${wait}s waiting for $lock" >&2
		exit 75
	fi
	sleep 1
done
echo "$$ $(date)" > "$lock/owner"
trap 'rm -rf "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
MOCHILA_GRADLE_LOCK_HELD=$lock
export MOCHILA_GRADLE_LOCK_HELD
"$@"
