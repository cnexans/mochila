#!/usr/bin/env bash
# Keeps the evidence of an instrumented test run (pass or fail) under e2e-artifacts/android/<UTC time>/:
# the JUnit XML results, the additional test output (exports, diagnostics/ screenshots and dumpsys of failed tests)
# and the device log. Gradle overwrites its copies on the next run; these stay (the last 5 runs are kept).
#
#   save-test-artifacts.sh <adb> <serial> <android dir> <artifacts dir>
set -uo pipefail

adb="$1"
serial="$2"
android="$3"
root="$4/android"
dest="$root/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$dest"
results="$android/app/build/outputs/androidTest-results/connected"
extra="$android/app/build/outputs/connected_android_test_additional_output"
[ -d "$results" ] && cp -R "$results" "$dest/results"
[ -d "$extra" ] && cp -R "$extra" "$dest/additional-output"
"$adb" -s "$serial" logcat -d -v threadtime >"$dest/logcat.txt" 2>/dev/null || true
# Older runs beyond the last 5 go.
runs="$(ls -1d "$root"/*/ 2>/dev/null | sort)"
count="$(printf '%s\n' "$runs" | grep -c . || true)"
printf '%s\n' "$runs" | awk -v n="$count" 'NF && NR <= n - 5' | while read -r old; do rm -rf "${old:?}"; done
echo "test evidence: $dest"
