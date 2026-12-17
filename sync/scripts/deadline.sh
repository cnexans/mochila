#!/bin/bash
# deadline.sh SECONDS command [args…]
#
# Runs the command in its own process group and ends the whole group (SIGTERM, then SIGKILL after 5 s) when it outlives
# SECONDS, when this script is interrupted, and once the command exits. `swift test` runs each suite in xctest child
# processes: a hung test (or a killed `swift test`) used to leave them sleeping for hours with parent PID 1, holding
# the build directory. Exits with the command's status, or 124 on the deadline.
set -u
[ $# -ge 2 ] || { echo "usage: deadline.sh SECONDS command [args…]" >&2; exit 2; }
secs=$1; shift
set -m  # background jobs get their own process group
"$@" &
pid=$!
end_group() { kill -TERM -"$pid" 2>/dev/null && { for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 -"$pid" 2>/dev/null || return; sleep 0.5; done; kill -KILL -"$pid" 2>/dev/null; }; true; }
( sleep "$secs"; echo "deadline.sh: '$1' still running after $secs s; ending its process group" >&2; touch "${TMPDIR:-/tmp}/deadline.$pid"; kill -TERM -"$pid" 2>/dev/null; sleep 5; kill -KILL -"$pid" 2>/dev/null ) &
watchdog=$!
set +m  # no job status lines («Terminated: 15») on stderr
trap 'end_group; kill -TERM -"$watchdog" 2>/dev/null; exit 130' INT TERM HUP
wait "$pid"; rc=$?
kill -TERM -"$watchdog" 2>/dev/null
end_group  # stragglers of the group (xctest children of an exited swift test)
if [ -f "${TMPDIR:-/tmp}/deadline.$pid" ]; then rm -f "${TMPDIR:-/tmp}/deadline.$pid"; exit 124; fi
exit "$rc"
