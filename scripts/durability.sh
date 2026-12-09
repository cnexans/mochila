#!/usr/bin/env bash
# Durability (docs/SPEC.md acceptance 14): kill -9 while inking never corrupts the library and keeps every
# committed stroke.
#
# Builds the CLI, then for ROUNDS rounds runs a loop of CLI writes against a temporary LIBRETA_HOME —
# `libreta new stroke --random STROKES` (one operation = one transaction of STROKES strokes, like one lasso
# gesture) and `libreta new text` — and kills it with `kill -9` at a random moment (often mid-write).
# Afterwards:
#   1. PRAGMA integrity_check is "ok", foreign_key_check is empty, and the library opens with the CLI;
#   2. every element the CLI acknowledged (exit 0, ids printed) is present;
#   3. no partial operation: every operation's elements all exist, every element belongs to one operation
#      (stroke batches are all-or-nothing), and each `--random` operation has exactly STROKES changes;
#   4. the library accepts writes, undo and redo after the crashes.
#
# Usage: scripts/durability.sh                 (ROUNDS=8 MIN_MS=300 MAX_MS=1500 STROKES=20 by default)
#        LIBRETA_BIN=/path/to/libreta ROUNDS=20 scripts/durability.sh
# Never touches the user's library: LIBRETA_HOME is a fresh mktemp directory. Compatible with bash 3.2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUNDS="${ROUNDS:-8}"
MIN_MS="${MIN_MS:-300}"
MAX_MS="${MAX_MS:-1500}"
STROKES="${STROKES:-20}"
ARTIFACTS="${ARTIFACTS:-$ROOT/e2e-artifacts/durability}"

log() { printf '[durability] %s\n' "$*"; }
fail() {
    printf '[durability] FAIL: %s\n' "$*" >&2
    mkdir -p "$ARTIFACTS"
    cp -R "$WORK" "$ARTIFACTS/" 2>/dev/null || true
    printf '[durability] library and logs kept in %s and copied to %s\n' "$WORK" "$ARTIFACTS" >&2
    exit 1
}

command -v sqlite3 >/dev/null || { echo "sqlite3 is required" >&2; exit 1; }

if [ -z "${LIBRETA_BIN:-}" ]; then
    log "building the CLI"
    (cd "$ROOT" && swift build --product libreta >/dev/null)
    LIBRETA_BIN="$ROOT/.build/debug/libreta"
fi
[ -x "$LIBRETA_BIN" ] || { echo "libreta binary not found: $LIBRETA_BIN" >&2; exit 1; }

WORK="$(mktemp -d -t libreta-durability)"
LIB="$WORK/library"
ACK="$WORK/acknowledged-ids.txt"
OPS="$WORK/acknowledged-ops.txt"
ERRORS="$WORK/cli-errors.log"
mkdir -p "$LIB"
: > "$ACK"; : > "$OPS"; : > "$ERRORS"
export LIBRETA_HOME="$LIB"
DB="$LIB/libreta.sqlite"

libreta() { "$LIBRETA_BIN" "$@" --home "$LIB" --json; }

cleanup() {
    # Never leave a writer behind (the pattern only matches processes of this run's library).
    pkill -9 -f -- "$LIB" 2>/dev/null || true
}
trap cleanup EXIT

libreta new notebook "Durabilidad" --pages 3 >/dev/null || fail "cannot create the notebook"
NB="$(sqlite3 "$DB" "SELECT id FROM notebooks LIMIT 1;")"
[ -n "$NB" ] || fail "cannot create the notebook"

# Writes until killed. Records the element ids of every acknowledged write, and the op seq of stroke batches.
writer_loop() {
    local round="$1" n=0 out
    while :; do
        n=$((n + 1))
        if [ $((n % 4)) -eq 0 ]; then
            out="$(libreta new text "$NB" "texto $round-$n" --page $(( n % 3 + 1 )) 2>>"$ERRORS")" || continue
            printf '%s\n' "$out" | grep -oE '"id":"[a-z0-9]{16}"' | head -1 | cut -d'"' -f4 >> "$ACK"
        else
            out="$(libreta new stroke "$NB" --random "$STROKES" --seed "$round$n" --page $(( n % 3 + 1 )) 2>>"$ERRORS")" || continue
            printf '%s\n' "$out" | sed -E 's/.*"elementIds":\[([^]]*)\].*/\1/' | tr ',' '\n' | tr -d '"' >> "$ACK"
            printf '%s\n' "$out" | sed -E 's/.*"operation":([0-9]+).*/\1/' >> "$OPS"
        fi
    done
}

random_sleep() {
    local ms=$(( MIN_MS + RANDOM % (MAX_MS - MIN_MS + 1) ))
    sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
}

log "library: $LIB"
for ((round = 1; round <= ROUNDS; round++)); do
    writer_loop "$round" &
    writer=$!
    random_sleep
    # kill -9 the CLI process that is (most likely) in the middle of a write, then the loop.
    pkill -9 -f -- "$LIB" 2>/dev/null || true
    { kill -9 "$writer"; wait "$writer"; } 2>/dev/null || true
    pkill -9 -f -- "$LIB" 2>/dev/null || true
    sleep 0.1
    acked=$(grep -c . "$ACK" || true)
    log "round $round/$ROUNDS: killed after $acked acknowledged elements so far"
    libreta list >/dev/null 2>>"$ERRORS" || fail "the library does not open after round $round"
done

# --- Verification -------------------------------------------------------------------------------------
integrity="$(sqlite3 "$DB" 'PRAGMA integrity_check;')"
[ "$integrity" = "ok" ] || fail "PRAGMA integrity_check returned: $integrity"
fk="$(sqlite3 "$DB" 'PRAGMA foreign_key_check;')"
[ -z "$fk" ] || fail "PRAGMA foreign_key_check: $fk"
check="$(libreta check)" || fail "libreta check failed: $check"
log "integrity_check ok, foreign keys ok"

live="$WORK/live-ids.txt"
sqlite3 "$DB" "SELECT id FROM elements;" | sort > "$live"
# (A line cut short by the kill — the CLI answered but the loop died while recording — is not an ack.)
grep -E '^[a-km-np-z2-9]{16}$' "$ACK" | sort -u > "$WORK/acked-sorted.txt" || true
missing="$(comm -23 "$WORK/acked-sorted.txt" "$live")"
[ -z "$missing" ] || fail "acknowledged elements missing after kill -9: $(echo "$missing" | head -5 | tr '\n' ' ')"

# Every element was written by exactly one operation, and every operation's elements exist.
in_ops="$WORK/op-ids.txt"
sqlite3 "$DB" "SELECT json_extract(c.value, '\$.id') FROM operations o, json_each(o.changes_json) c WHERE o.entry = 'op';" | sort > "$in_ops"
[ "$(sort -u "$in_ops" | wc -l)" -eq "$(wc -l < "$in_ops")" ] || fail "an element appears in two operations"
diff -q "$live" "$in_ops" >/dev/null || fail "elements and operations disagree (partial operation): $(comm -3 "$live" "$in_ops" | head -5 | tr '\n' ' ')"
bad_ops="$(sqlite3 "$DB" "SELECT seq FROM operations WHERE entry = 'op' AND kind = 'add' AND json_array_length(changes_json) NOT IN (1, $STROKES);")"
[ -z "$bad_ops" ] || fail "operations with a partial batch: $bad_ops"
while read -r seq; do
    [ -n "$seq" ] || continue
    n="$(sqlite3 "$DB" "SELECT json_array_length(changes_json) FROM operations WHERE seq = $seq;")"
    [ "$n" = "$STROKES" ] || fail "acknowledged operation $seq has ${n:-0}/$STROKES strokes"
done < <(grep -E '^[0-9]+$' "$OPS")

# Still writable, and undo/redo work on the recovered log.
libreta new stroke "$NB" --random 2 --seed 99 >/dev/null || fail "the library does not accept writes after the crashes"
libreta undo "$NB" >/dev/null || fail "undo fails after the crashes"
libreta redo "$NB" >/dev/null || fail "redo fails after the crashes"
[ "$(sqlite3 "$DB" 'PRAGMA integrity_check;')" = "ok" ] || fail "integrity after the final writes"

acked_count="$(wc -l < "$WORK/acked-sorted.txt" | tr -d ' ')"
live_count="$(wc -l < "$live" | tr -d ' ')"
ops_count="$(grep -c . "$OPS" || true)"
log "OK: $ROUNDS kill -9 rounds; $acked_count acknowledged elements ($ops_count stroke batches of $STROKES) all present; $(( live_count - acked_count )) committed-but-unacknowledged; no partial operation"
trap - EXIT
cleanup
rm -rf "$WORK"
