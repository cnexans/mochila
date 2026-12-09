#!/usr/bin/env bash
# Performance, no-UI half (docs/SPEC.md acceptance 12): a 300-page notebook opens fast and a page with
# 2000 strokes loads fast through the same core queries the apps use.
#
# 1. Seeds, in a temporary LIBRETA_HOME, a 300-page notebook and a page with 2000 random strokes plus text.
# 2. Times CLI commands (cold process each time: open + query + JSON): show (300 pages), show --page (2000
#    strokes), show --page --points (decodes every point), list, search, export, render --png. Each median must
#    stay under PERF_MAX_MS (default 1500 ms on a debug build).
#    Then a 100-page notebook is exported with --pdf and the PDF imported back: the import must take less than
#    PERF_PDF_MAX_MS (default 10000 ms) and its text must be searchable.
# 3. Runs the core timing tests (LibretaCoreTests.PerformanceTests: 300-page open < 1 s, 2000-stroke page
#    load + decode, culling queries).
#
# The UI half (pan/zoom frame times, wet ink) is `make perf-ui`.
#
# Usage: scripts/perf.sh   (PERF_RUNS=5 PERF_MAX_MS=1500; LIBRETA_BIN to reuse a built binary;
#                           SKIP_XCTEST=1 to skip step 3)
# Never touches the user's library. Compatible with bash 3.2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNS="${PERF_RUNS:-5}"
MAX_MS="${PERF_MAX_MS:-1500}"

log() { printf '[perf] %s\n' "$*"; }
fail() { printf '[perf] FAIL: %s\n' "$*" >&2; exit 1; }

if [ -z "${LIBRETA_BIN:-}" ]; then
    log "building the CLI"
    (cd "$ROOT" && swift build --product libreta >/dev/null)
    LIBRETA_BIN="$ROOT/.build/debug/libreta"
fi
[ -x "$LIBRETA_BIN" ] || fail "libreta binary not found: $LIBRETA_BIN"

WORK="$(mktemp -d -t libreta-perf)"
trap 'rm -rf "$WORK"' EXIT
LIB="$WORK/library"
mkdir -p "$LIB"
export LIBRETA_HOME="$LIB"

libreta() { "$LIBRETA_BIN" "$@" --home "$LIB" --json; }
now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'; }

# --- Seed ---------------------------------------------------------------------------------------------
start=$(now_ms)
libreta new notebook "Tesis" --pages 300 >/dev/null || fail "creating the 300-page notebook failed"
libreta new stroke "Tesis" --page 1 --random 2000 --seed 42 >/dev/null || fail "seeding 2000 strokes failed"
for i in 1 2 3 4 5; do
    libreta new text "Tesis" "## Capítulo $i\nLa **energía** cinética es \$\\frac{1}{2}mv^2\$" --page $((i * 50)) >/dev/null
done
log "seeded 300 pages + 2000 strokes: $(( $(now_ms) - start )) ms"

pages=$(libreta show "Tesis" | grep -o '"notebookId"' | wc -l | tr -d ' ')
[ "$pages" -eq 300 ] || fail "show returned $pages pages, expected 300"
strokes=$(libreta show "Tesis" --page 1 | grep -o '"kind":"stroke"' | wc -l | tr -d ' ')
[ "$strokes" -eq 2000 ] || fail "page 1 has $strokes strokes, expected 2000"

# --- Timings ------------------------------------------------------------------------------------------
measure() {
    local name="$1"; shift
    local samples="" r t0 ms median worst
    for ((r = 0; r < RUNS; r++)); do
        t0=$(now_ms)
        "$@" > /dev/null || fail "$name failed"
        ms=$(( $(now_ms) - t0 ))
        samples="$samples $ms"
    done
    median=$(printf '%s\n' $samples | sort -n | awk -v n="$RUNS" 'NR == int((n + 1) / 2) {print}')
    worst=$(printf '%s\n' $samples | sort -n | tail -1)
    printf '[perf] %-30s median %5d ms   worst %5d ms\n' "$name" "$median" "$worst"
    [ "$median" -le "$MAX_MS" ] || fail "$name median ${median} ms > ${MAX_MS} ms"
}

log "timing CLI commands ($RUNS cold runs each, limit ${MAX_MS} ms)"
measure "show (300 pages)"               libreta show "Tesis"
measure "show --page 1 (2000 strokes)"   libreta show "Tesis" --page 1
measure "show --page 1 --points"         libreta show "Tesis" --page 1 --points
measure "show --page 150"                libreta show "Tesis" --page 150
measure "list"                           libreta list
measure "search"                         libreta search "energia"
measure "export .libreta"                libreta export "Tesis" -o "$WORK/tesis.libreta"
measure "render --png (2000 strokes)"    libreta render "Tesis" --page 1 --scale 1 -o "$WORK/page1.png"

# --- PDF (docs/SPEC.md: a 100-page PDF imports in under 10 s) ----------------------------------------------
PDF_MAX_MS="${PERF_PDF_MAX_MS:-10000}"
libreta new notebook "Cien" --pages 100 --template grid-5 >/dev/null || fail "creating the 100-page notebook failed"
for p in 1 25 50 75 100; do
    libreta new stroke "Cien" --page "$p" --random 50 --seed "$p" >/dev/null
    libreta new text "Cien" "## Página $p\nTexto buscable número $p con \$x^$p\$" --page "$p" >/dev/null
done
t0=$(now_ms)
libreta export "Cien" --pdf -o "$WORK/cien.pdf" >/dev/null || fail "export --pdf failed"
log "export --pdf (100 pages): $(( $(now_ms) - t0 )) ms, $(wc -c < "$WORK/cien.pdf" | tr -d ' ') bytes"
t0=$(now_ms)
imported=$(libreta import "$WORK/cien.pdf") || fail "import of the 100-page PDF failed"
ms=$(( $(now_ms) - t0 ))
printf '[perf] %-30s %5d ms (limit %d ms)\n' "import PDF (100 pages)" "$ms" "$PDF_MAX_MS"
case "$imported" in *'"pageCount":100'*) ;; *) fail "the imported PDF does not have 100 pages: $imported" ;; esac
[ "$ms" -le "$PDF_MAX_MS" ] || fail "import PDF ${ms} ms > ${PDF_MAX_MS} ms"
hits=$(libreta search "buscable" | grep -o '"pageId"' | wc -l | tr -d ' ')
[ "$hits" -ge 10 ] || fail "search found $hits hits for the PDF text, expected 10 (5 text boxes + 5 PDF pages)"

# --- Core timing tests --------------------------------------------------------------------------------
if [ "${SKIP_XCTEST:-0}" != "1" ]; then
    log "core timing tests"
    (cd "$ROOT" && LIBRETA_HOME="$WORK/xctest-home" swift test --filter 'LibretaCoreTests.PerformanceTests' 2>&1 \
        | grep -E "\[perf\]|Executed|error:") || fail "core perf tests failed"
fi
log "OK"
