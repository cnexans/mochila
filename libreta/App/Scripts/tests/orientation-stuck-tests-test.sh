#!/bin/bash
# Self-test of App/Scripts/orientation-stuck-tests.sh (run by `make make-check`): which failed UI tests `make e2e-ipad`
# reruns on a rebooted simulator. Regression (review round 7): two tests failed with SIMULATOR-ORIENTATION-STUCK and
# neither was rerun, because the target only retried a run with exactly one failure.
set -u

script="$(cd "$(dirname "$0")/.." && pwd)/orientation-stuck-tests.sh"
dir="$(mktemp -d -t orientation-stuck-test)"
trap 'rm -rf "$dir"' EXIT
fails=0

STUCK='failed - SIMULATOR-ORIENTATION-STUCK: the window stayed (1210.0, 834.0) after rotating to portrait twice'

failure() { # <test identifier> <failure text>
	printf '{"failureText":"%s","targetName":"LibretaPadUITests","testIdentifierString":"%s","testName":"x"}' "$2" "$1"
}
summary() { # <failedTests> <failure json>...
	local n="$1"; shift
	local IFS=,
	printf '{"failedTests":%s,"passedTests":15,"skippedTests":0,"testFailures":[%s]}\n' "$n" "$*"
}
check() { # <name> <expected status> <expected output> <summary json>
	printf '%s' "$4" > "$dir/s.json"
	local out status
	out="$("$script" "$dir/s.json" 2> "$dir/err")"; status=$?
	if [ "$status" -ne "$2" ] || [ "$out" != "$3" ]; then
		echo "FAIL $1: status $status (expected $2), output:" >&2
		printf '%s\n' "$out" "--- expected:" "$3" "--- stderr:" >&2; cat "$dir/err" >&2
		fails=$((fails + 1))
	else
		echo "ok   $1"
	fi
}

A=ChromePadUITests/test_editorHintAndSmallTargets
B=ChromePadUITests/test_libraryHeaderFitsInPortrait
C=EditorPadUITests/test_CA5_erasersAndLasso

check "two stuck rotations: both rerun (round 7)" 0 \
	"-only-testing:LibretaPadUITests/$A
-only-testing:LibretaPadUITests/$B" \
	"$(summary 2 "$(failure "$A()" "$STUCK")" "$(failure "$B()" "$STUCK")")"
check "one stuck rotation" 0 "-only-testing:LibretaPadUITests/$B" \
	"$(summary 1 "$(failure "$B()" "$STUCK")")"
check "a test stuck twice is rerun once" 0 "-only-testing:LibretaPadUITests/$A" \
	"$(summary 1 "$(failure "$A()" "$STUCK")" "$(failure "$A()" "$STUCK")")"
check "a stuck rotation and a real failure: no rerun" 1 "" \
	"$(summary 2 "$(failure "$A()" "$STUCK")" "$(failure "$C()" "XCTAssertEqual failed")")"
check "a failure without the marker: no rerun" 1 "" \
	"$(summary 1 "$(failure "$B()" 'XCTAssertLessThan failed: not in portrait')")"
check "a failed test without a failure entry (crash): no rerun" 1 "" \
	"$(summary 2 "$(failure "$A()" "$STUCK")")"
check "no failure: nothing to rerun" 1 "" '{"failedTests":0,"passedTests":17,"skippedTests":0,"testFailures":[]}'
check "no failure list" 1 "" '{"failedTests":0,"passedTests":17,"skippedTests":0}'
check "odd identifier is refused" 2 "" \
	"$(summary 1 "$(failure 'ChromePadUITests/test x; rm -rf' "$STUCK")")"
check "unreadable summary" 2 "" 'not json'
"$script" "$dir/missing.json" > /dev/null 2>&1; [ $? -eq 2 ] && echo "ok   missing result" || { echo "FAIL missing result" >&2; fails=$((fails + 1)); }

[ "$fails" -eq 0 ] || { echo "orientation-stuck-tests-test: $fails failure(s)" >&2; exit 1; }
echo "orientation-stuck-tests-test: OK"
