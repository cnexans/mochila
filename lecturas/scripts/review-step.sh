#!/bin/bash
# Usage: scripts/review-step.sh [quick|core|full|check]   (check: only the working-tree check below)
set -eu
cd "$(dirname "$0")/.."
mode=${1:-quick}
case "$mode" in quick|core|full|check) ;; *) echo "Expected quick, core, full or check" >&2; exit 2;; esac
# Only the trees this review builds count: lecturas, libreta (consumed by path) and sync (the libreta Android build
# includes it). Untracked files there (a stray test file would be compiled) block the review; files elsewhere in the
# repository (docs, screenshots) do not.
dirty() { git status --porcelain -- . ../libreta ../sync; }
if [[ -n $(dirty) ]]; then
    echo "Uncommitted changes. Review the working tree before testing a commit." >&2
    exit 1
fi
if [[ $mode == check ]]; then echo "Working tree clean (lecturas, libreta, sync)"; exit 0; fi
head=$(git rev-parse HEAD)
dir="e2e-artifacts/reviews/$head"
mkdir -p "$dir"
out=$(mktemp -d "$dir/$mode.XXXXXX")
echo "Review logs: $out"
failed=0
blocked=0
run() {
    local label=$1
    shift
    if "$@" >"$out/$label.log" 2>&1; then
        echo "PASS $label" | tee -a "$out/summary"
    else
        local rc=$?
        if grep -Eq 'BLOCKED:|sandbox-exec: sandbox_apply: Operation not permitted|java.net.SocketException: Operation not permitted' "$out/$label.log"; then
            echo "BLOCKED $label ($rc)" | tee -a "$out/summary"
            blocked=1
        else
            echo "FAIL $label ($rc)" | tee -a "$out/summary"
            failed=1
        fi
        tail -n 8 "$out/$label.log"
    fi
}
run diff git show --check "$head"
run swift-parse find App/Shared App/Lecturas App/LecturasPad App/LecturasUITests App/LecturasPadUITests App/LecturasTests -name '*.swift' -exec swiftc -frontend -parse '{}' +
run core-parse find Sources/LecturasCore -name '*.swift' -exec swiftc -frontend -parse '{}' +
if [[ -d Sources/lecturas ]]; then
    run cli-parse find Sources/lecturas -name '*.swift' -exec swiftc -frontend -parse '{}' +
fi
for suite in Tests/*Tests; do
    run "$(basename "$suite")-parse" find "$suite" -name '*.swift' -exec swiftc -frontend -parse '{}' +
done
core_tests() {
    # Opt in only for trusted packages inside a restricted host that rejects nested sandbox-exec.
    if [[ ${LECTURAS_RESTRICTED_HOST:-0} == 1 ]]; then
        run core scripts/with-temp-homes.sh swift test --disable-sandbox
    else
        run core scripts/with-temp-homes.sh swift test
    fi
}
case "$mode" in
    core) core_tests ;;
    full)
        for target in make-check e2e-noui app-test e2e-ipad-all android e2e-android e2e-ui perf-ui; do
            run "$target" make "$target"
        done
        if grep -q '^BLOCKED e2e-noui ' "$out/summary"; then core_tests; fi
        for target in e2e-noui app-test; do
            run "libreta-$target" make -C ../libreta "$target"
        done ;;
esac
if [[ $(git rev-parse HEAD) != "$head" || -n $(dirty) ]]; then
    echo "Working tree changed during review" | tee -a "$out/summary"
    exit 1
fi
if (( failed )); then exit 1; fi
if (( blocked )); then exit 3; fi
exit 0
