#!/usr/bin/env bash
# Self-test of review-step.sh's working-tree check (part of `make make-check`): in a throwaway repository with the
# lecturas/libreta/sync layout, untracked files outside the reviewed trees (docs screenshots) do not block the review,
# while untracked or modified files inside lecturas, libreta or sync do.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d -t lecturas-review-step-test)"
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
mkdir -p "$repo/lecturas/scripts" "$repo/libreta" "$repo/sync" "$repo/docs"
cp "$ROOT/scripts/review-step.sh" "$repo/lecturas/scripts/"
echo a > "$repo/libreta/a"; echo s > "$repo/sync/s"; echo d > "$repo/docs/d"
git -C "$repo" init -q
git -C "$repo" -c user.name=t -c user.email=t@t add -A
git -C "$repo" -c user.name=t -c user.email=t@t commit -qm init
check() { "$repo/lecturas/scripts/review-step.sh" check > /dev/null 2>&1; }
fail() { echo "review-step-test: $1" >&2; exit 1; }
check || fail "a clean tree was refused"
mkdir -p "$repo/docs/e2e/round-1"; echo png > "$repo/docs/e2e/round-1/shot.png"
check || fail "an untracked file outside lecturas, libreta and sync blocked the review"
for f in lecturas/Probe.swift libreta/Probe.swift sync/Probe.swift; do
	echo x > "$repo/$f"
	! check || fail "untracked $f did not block the review"
	rm "$repo/$f"
done
echo changed > "$repo/libreta/a"
! check || fail "a modified tracked file in libreta did not block the review"
echo "review-step-test: OK"
