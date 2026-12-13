#!/bin/bash
# Runs an `xcodebuild … test` command under deadlines, so a test runner that never starts (suspended waiting for a
# debugger because a macOS "Developer Tools Access" prompt is pending, a wedged simulator, a stuck app) cannot hold
# the shared GUI lock forever (docs/APP_NOTES.md "UI tests" and "iPad tests").
#
#   xcodebuild-watchdog.sh [--start S] [--total T] [--log FILE] [--runner NAME] -- command [args…]
#
#   --start S     fail when no "Test Case … started" line appeared after S seconds (default 300; 0 = no check)
#   --total T     fail when the command still runs after T seconds (default 1800)
#   --log FILE    where the command's output goes (it is also streamed to stdout); default: a temporary file
#   --runner NAME process name of the test runner (e.g. LibretaPadUITests-Runner), for the diagnosis
#
# Exit status: the command's, or 124 when a deadline stopped it ("no test started" or "too long"); then a diagnosis
# is printed on stderr: the runner's process state (T = suspended: it waits for a debugger), a pending
# authorization dialog (SecurityAgent) and DevToolsSecurity's status. The command runs in its own process group,
# which is terminated (then killed) as a whole.
set -u

start=300
total=1800
log=""
runner=""
while [ $# -gt 0 ]; do
	case "$1" in
		--start) start="$2"; shift 2 ;;
		--total) total="$2"; shift 2 ;;
		--log) log="$2"; shift 2 ;;
		--runner) runner="$2"; shift 2 ;;
		--) shift; break ;;
		*) echo "xcodebuild-watchdog: unknown option $1" >&2; exit 2 ;;
	esac
done
[ $# -gt 0 ] || { echo "xcodebuild-watchdog: no command" >&2; exit 2; }
[ -n "$log" ] || log="$(mktemp -t xcodebuild-watchdog)"
: > "$log"

diagnose() {
	echo "" >&2
	echo "xcodebuild-watchdog: $1; stopping the run." >&2
	if [ -n "$runner" ]; then
		local procs
		procs="$(ps -axo pid=,stat=,etime=,comm= | grep -F "$runner" | grep -v grep || true)"
		if [ -z "$procs" ]; then
			echo "  the test runner ($runner) is not running: it was never launched (simulator or build problem)." >&2
		else
			echo "  test runner processes (pid, state, elapsed):" >&2
			echo "$procs" | sed 's/^/    /' >&2
			if echo "$procs" | awk '{print $2}' | grep -q '^T'; then
				echo "  the runner is SUSPENDED (state T): it waits for a debugger to attach. That needs developer" >&2
				echo "  tools access: answer the 'Developer Tools Access' prompt or run 'sudo DevToolsSecurity -enable'." >&2
			fi
		fi
	fi
	if pgrep -x SecurityAgent > /dev/null 2>&1; then
		echo "  a macOS authorization dialog (SecurityAgent) is open: it blocks UI tests until someone answers it." >&2
	fi
	echo "  $(DevToolsSecurity -status 2>&1 | head -1)" >&2
	echo "  log: $log" >&2
}

# The command leads its own process group (perl's setpgrp), so it can be stopped with every child it started.
perl -e 'setpgrp(0, 0); exec @ARGV or die "exec: $!\n"' "$@" > "$log" 2>&1 &
pid=$!
tail -n +1 -f "$log" &
tailpid=$!

began=$SECONDS
reason=""
while kill -0 "$pid" 2> /dev/null; do
	sleep 2
	elapsed=$((SECONDS - began))
	if [ "$start" -gt 0 ] && [ "$elapsed" -ge "$start" ] && ! grep -q "Test [Cc]ase .* started" "$log"; then
		reason="no test started within ${start} s"
		break
	fi
	if [ "$elapsed" -ge "$total" ]; then
		reason="the run took more than ${total} s"
		break
	fi
done

if [ -n "$reason" ]; then
	sleep 1
	kill "$tailpid" 2> /dev/null
	wait "$tailpid" 2> /dev/null
	diagnose "$reason"
	# (bash reports the killed job on stderr when it reaps it: not useful here.)
	{
		kill -TERM -- "-$pid"
		for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" || break; sleep 1; done
		kill -KILL -- "-$pid"
		wait "$pid"
	} 2> /dev/null
	exit 124
fi

wait "$pid"
status=$?
sleep 0.5
kill "$tailpid" 2> /dev/null
wait "$tailpid" 2> /dev/null
exit $status
