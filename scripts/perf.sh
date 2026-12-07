#!/usr/bin/env bash
# Acceptance criterion 6 (no-UI half): a 500-card board loads and renders fast through the same core
# queries the app and agents use.
#
# 1. Seeds a 500-card board (one `apply` plan: 470 notes, 10 columns with 2 cards each, 150 connections)
#    in a temporary LIENZO_HOME, plus a 3-level board hierarchy with references.
# 2. Times the CLI commands an agent runs on it (cold process each time: open + query + render):
#    show md/json, ls, tree, neighbors, backlinks, path, search, export. Each must stay under
#    PERF_MAX_MS (default 1500 ms on a debug build) and the median is reported.
# 3. Runs the XCTest measure tests of the core on 500 cards (snapshot load, ls + markdown render).
#
# The UI half (launch onto the 500-card board, pan/zoom) is PerformanceUITests in the XCUITest suite.
#
# Usage: scripts/perf.sh   (PERF_RUNS=5 PERF_MAX_MS=1500; LIENZO_BIN to reuse a built binary;
#                           SKIP_XCTEST=1 to skip step 3)
# Never touches the user's library. Compatible with macOS's bash 3.2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNS="${PERF_RUNS:-5}"
MAX_MS="${PERF_MAX_MS:-1500}"
CARDS=500

log() { printf '[perf] %s\n' "$*"; }
fail() { printf '[perf] FAIL: %s\n' "$*" >&2; exit 1; }

if [ -z "${LIENZO_BIN:-}" ]; then
    log "building the CLI"
    (cd "$ROOT" && swift build --product lienzo >/dev/null)
    LIENZO_BIN="$ROOT/.build/debug/lienzo"
fi
[ -x "$LIENZO_BIN" ] || fail "lienzo binary not found: $LIENZO_BIN"

WORK="$(mktemp -d -t lienzo-perf)"
trap 'rm -rf "$WORK"' EXIT
LIB="$WORK/library"
mkdir -p "$LIB"
export LIENZO_HOME="$LIB" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 LIENZO_ACTOR="agent:perf"

lienzo() { "$LIENZO_BIN" --home "$LIB" --format json "$@"; }
now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'; }

# --- Seed -------------------------------------------------------------------------------------------
lienzo board new "Proyecto" >/dev/null
lienzo board new "Mapa grande" --parent "/Proyecto" >/dev/null
lienzo board new "Detalle" --parent "/Proyecto/Mapa grande" >/dev/null
lienzo add note "/Proyecto/Mapa grande/Detalle" "Destino del camino" >/dev/null

plan="$WORK/plan.json"
{
    printf '{"intent":"perf seed","ops":['
    sep=""
    count=0
    for ((c = 0; c < 10; c++)); do
        printf '%s{"op":"add","kind":"column","title":"Columna %d","ref":"c%d","x":%d,"y":-800}' "$sep" "$c" "$c" $((c * 300))
        sep=","
        count=$((count + 1))
        for ((k = 0; k < 2; k++)); do
            printf ',{"op":"add","text":"Tarea %d.%d","in":"$c%d"}' "$c" "$k" "$c"
            count=$((count + 1))
        done
    done
    i=0
    while [ "$count" -lt "$CARDS" ]; do
        if [ $((i % 7)) -eq 0 ]; then
            text="## Tema $i\\n- [ ] revisar\\n- [x] hecho\\n[[Detalle]]"
        else
            text="Idea $i: texto de ejemplo para medir"
        fi
        printf ',{"op":"add","text":"%s","ref":"n%d","x":%d,"y":%d}' "$text" "$i" $(((i % 25) * 260)) $(((i / 25) * 160))
        i=$((i + 1))
        count=$((count + 1))
    done
    notes=$i
    for ((k = 0; k < 150; k++)); do
        printf ',{"op":"connect","from":"$n%d","to":"$n%d"}' "$k" $(((k * 7 + 1) % notes))
    done
    printf ',{"op":"link","to":"/Proyecto/Mapa grande/Detalle#Destino del camino","x":-400,"y":0}'
    printf ']}'
} > "$plan"

start=$(now_ms)
lienzo apply "/Proyecto/Mapa grande" -f "$plan" >/dev/null || fail "seeding the 500-card board failed"
log "seeded 500 cards + 150 connections in one batch: $(( $(now_ms) - start )) ms"

items=$(lienzo ls "/Proyecto/Mapa grande" | grep -o '"kind":"' | wc -l | tr -d ' ')
[ "$items" -ge "$CARDS" ] || fail "ls returned $items cards, expected >= $CARDS"

first_note=$(lienzo ls "/Proyecto/Mapa grande" | grep -o '"id":"[a-z0-9]*","inConnections"' | head -1 | cut -d'"' -f4)

# --- Timings ----------------------------------------------------------------------------------------
results="$WORK/results.txt"
: > "$results"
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
    printf '%-28s median %5d ms   worst %5d ms\n' "$name" "$median" "$worst" | tee -a "$results"
    [ "$median" -le "$MAX_MS" ] || fail "$name median ${median} ms > ${MAX_MS} ms"
}

log "timing CLI queries on the 500-card board ($RUNS cold runs each, limit ${MAX_MS} ms)"
measure "show --format md"       lienzo show "/Proyecto/Mapa grande" --format md
measure "show --format json"     lienzo show "/Proyecto/Mapa grande" --format json
measure "ls"                     lienzo ls "/Proyecto/Mapa grande"
measure "tree"                   lienzo tree
measure "neighbors --depth 2"    lienzo neighbors "$first_note" --depth 2
measure "backlinks"              lienzo backlinks "/Proyecto/Mapa grande/Detalle"
measure "path"                   lienzo path "$first_note" "/Proyecto/Mapa grande/Detalle#Destino del camino"
measure "search"                 lienzo search "idea"
measure "export --format lienzo" lienzo export "/Proyecto/Mapa grande" --format lienzo -o "$WORK/export.lienzo"

# --- Core XCTest measures ---------------------------------------------------------------------------
if [ "${SKIP_XCTEST:-0}" != "1" ]; then
    log "core measure tests (500 cards)"
    (cd "$ROOT" && LIENZO_HOME="$WORK/xctest-home" swift test \
        --filter 'LienzoCoreTests.PerformanceTests' 2>&1 \
        | grep -E "measured|Executed|error:" ) || fail "core perf tests failed"
fi
log "OK"
