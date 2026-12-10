#!/bin/bash
# Which UI tests of a run failed only because the simulator ignored rotation (docs/APP_NOTES.md "iPad tests").
#
#   orientation-stuck-tests.sh <result.xcresult | summary.json> [marker]
#
# Reads the run's summary (`xcrun xcresulttool get test-results summary`, or that JSON saved to a file) and, when the
# run has failures and every one of them carries the marker (default SIMULATOR-ORIENTATION-STUCK, written by
# PadUITestCase.rotate(to:)), prints one `-only-testing:<target>/<class>/<method>` argument per failed test, each on
# its own line, and exits 0: `make e2e-ipad` reboots the simulator and runs exactly those tests again.
#
# Exit status: 0 = every failure is a stuck rotation (the arguments are printed); 1 = not a rotation-only failure (no
# failure, another failure, or a failed test without a failure entry, e.g. a crash): nothing is retried; 2 = the
# summary cannot be read.
set -u

input="${1:-}"
marker="${2:-SIMULATOR-ORIENTATION-STUCK}"
[ -n "$input" ] || { echo "usage: $0 <result.xcresult | summary.json> [marker]" >&2; exit 2; }

summary="$(mktemp -t orientation-stuck)"
trap 'rm -f "$summary"' EXIT
if [ -d "$input" ]; then
	xcrun xcresulttool get test-results summary --path "$input" > "$summary" 2> /dev/null || {
		echo "orientation-stuck-tests: cannot read the summary of $input" >&2; exit 2; }
elif [ -f "$input" ]; then
	cat "$input" > "$summary"
else
	echo "orientation-stuck-tests: no such result: $input" >&2; exit 2
fi

value() { plutil -extract "$1" raw -o - "$summary" 2> /dev/null; }

failed="$(value failedTests)" || { echo "orientation-stuck-tests: no failedTests in $input" >&2; exit 2; }
case "$failed" in '' | *[!0-9]*) echo "orientation-stuck-tests: bad failedTests '$failed' in $input" >&2; exit 2 ;; esac
[ "$failed" -gt 0 ] || exit 1
count="$(value testFailures)" || exit 1
case "$count" in '' | *[!0-9]*) echo "orientation-stuck-tests: bad testFailures in $input" >&2; exit 2 ;; esac

tests=""
i=0
while [ "$i" -lt "$count" ]; do
	text="$(value "testFailures.$i.failureText")" || text=""
	case "$text" in *"$marker"*) ;; *) exit 1 ;; esac
	target="$(value "testFailures.$i.targetName")" || target=""
	test="$(value "testFailures.$i.testIdentifierString")" || test=""
	test="${test%()}"
	case "$target/$test" in
		/* | */ | *//* | *[!A-Za-z0-9_/]* | */*/*/*) echo "orientation-stuck-tests: bad test identifier '$target/$test'" >&2; exit 2 ;;
		*/*/*) ;;
		*) echo "orientation-stuck-tests: bad test identifier '$target/$test'" >&2; exit 2 ;;
	esac
	# A test can fail more than once (several assertions): one argument per test.
	grep -qxF -- "-only-testing:$target/$test" <<< "$tests" || tests+="-only-testing:$target/$test"$'\n'
	i=$((i + 1))
done

# Every failed test must have its (stuck-rotation) failure listed; otherwise something else failed too.
listed="$(printf '%s' "$tests" | grep -c . || true)"
[ "$listed" -eq "$failed" ] || exit 1
printf '%s' "$tests"
