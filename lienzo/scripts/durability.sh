#!/usr/bin/env bash
# Acceptance criterion 7: force-quitting during writes loses no committed data.
#
# Builds the CLI, then for ROUNDS rounds runs a loop of CLI writes (single notes and 25-card `apply`
# plans, each its own transaction/batch) against a temporary LIENZO_HOME and kills it with `kill -9` at a
# random moment (often in the middle of a write). Afterwards:
#   1. PRAGMA integrity_check must be "ok" (and the library must still open with the CLI);
#   2. every write the CLI acknowledged (exit 0) must be present;
#   3. no partial batch: each 25-card plan is either fully present or absent;
#   4. every batch row has at least one change (no orphan batches).
#
# Usage: scripts/durability.sh            (ROUNDS=8 MIN_MS=300 MAX_MS=1500 by default)
#        LIENZO_BIN=/path/to/lienzo ROUNDS=20 scripts/durability.sh
# Never touches the user's library: LIENZO_HOME is a fresh mktemp directory.
# Compatible with macOS's bash 3.2.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUNDS="${ROUNDS:-8}"
MIN_MS="${MIN_MS:-300}"
MAX_MS="${MAX_MS:-1500}"
PLAN_SIZE=25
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

if [ -z "${LIENZO_BIN:-}" ]; then
    log "building the CLI"
    (cd "$ROOT" && swift build --product lienzo >/dev/null)
    LIENZO_BIN="$ROOT/.build/debug/lienzo"
fi
[ -x "$LIENZO_BIN" ] || { echo "lienzo binary not found: $LIENZO_BIN" >&2; exit 1; }

WORK="$(mktemp -d -t lienzo-durability)"
LIB="$WORK/library"
ACK="$WORK/acknowledged.txt"
ERRORS="$WORK/cli-errors.log"
mkdir -p "$LIB"
: > "$ACK"
: > "$ERRORS"
export LIENZO_HOME="$LIB" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1 LIENZO_ACTOR="agent:durability"
DB="$LIB/lienzo.sqlite"

lienzo() { "$LIENZO_BIN" --home "$LIB" --format json "$@"; }

cleanup() {
    # Never leave a writer behind (the pattern only matches processes of this run's library).
    pkill -9 -f -- "$LIB" 2>/dev/null || true
}
trap cleanup EXIT

lienzo board new "Durabilidad" >/dev/null || fail "cannot create the board"

# One `apply` plan of PLAN_SIZE notes "plan-<tag>-<i>" read from stdin.
plan_json() {
    local tag="$1" i ops=""
    for ((i = 0; i < PLAN_SIZE; i++)); do
        [ -n "$ops" ] && ops="$ops,"
        ops="$ops{\"op\":\"add\",\"text\":\"plan-$tag-$i\",\"x\":$(( (i % 5) * 260 )),\"y\":$(( (i / 5) * 140 + RANDOM % 4000 ))}"
    done
    printf '{"intent":"durability %s","ops":[%s]}' "$tag" "$ops"
}

# Writes until killed. Appends one line per acknowledged write: "note <text>" or "plan <tag>".
writer_loop() {
    local round="$1" n=0 text tag
    while :; do
        n=$((n + 1))
        if [ $((n % 3)) -eq 0 ]; then
            tag="$round-$n"
            if plan_json "$tag" | lienzo apply "Durabilidad" -f - --intent "plan $tag" >/dev/null 2>>"$ERRORS"; then
                printf 'plan %s\n' "$tag" >> "$ACK"
            fi
        else
            text="dur-$round-$n"
            if lienzo add note "Durabilidad" "$text" --intent "note $text" --at "$(( RANDOM % 3000 )),$(( RANDOM % 3000 ))" \
                >/dev/null 2>>"$ERRORS"; then
                printf 'note %s\n' "$text" >> "$ACK"
            fi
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
    # kill -9 the loop and the CLI process that is (most likely) in the middle of a write.
    { kill -9 "$writer"; wait "$writer"; } 2>/dev/null || true
    pkill -9 -f -- "$LIB" 2>/dev/null || true
    sleep 0.1
    acked=$(wc -l < "$ACK" | tr -d ' ')
    log "round $round/$ROUNDS: killed after $acked acknowledged writes so far"
    # The library must open and accept writes again after every crash.
    lienzo boards >/dev/null 2>>"$ERRORS" || fail "the library does not open after round $round"
done

# --- Verification ---------------------------------------------------------------------------------
integrity="$(sqlite3 "$DB" 'PRAGMA integrity_check;')"
[ "$integrity" = "ok" ] || fail "PRAGMA integrity_check returned: $integrity"
log "PRAGMA integrity_check: ok"

live_texts="$WORK/live-texts.txt"
sqlite3 "$DB" "SELECT json_extract(content, '\$.text') FROM items WHERE deleted = 0 AND kind = 'note';" | sort > "$live_texts"

acked_notes="$WORK/acked-notes.txt"
grep '^note ' "$ACK" | cut -d' ' -f2 | sort > "$acked_notes" || true
missing_notes="$(comm -23 "$acked_notes" "$live_texts")"
[ -z "$missing_notes" ] || fail "acknowledged notes missing after kill -9: $(echo "$missing_notes" | tr '\n' ' ')"

acked_plans="$WORK/acked-plans.txt"
grep '^plan ' "$ACK" | cut -d' ' -f2 | sort > "$acked_plans" || true
plan_counts="$WORK/plan-counts.txt"
grep '^plan-' "$live_texts" | sed -E 's/^plan-(.*)-[0-9]+$/\1/' | sort | uniq -c | awk '{print $2, $1}' > "$plan_counts" || true
while read -r tag; do
    count="$(awk -v t="$tag" '$1 == t {print $2}' "$plan_counts")"
    [ "${count:-0}" -eq "$PLAN_SIZE" ] || fail "acknowledged plan $tag has ${count:-0}/$PLAN_SIZE cards"
done < "$acked_plans"
partial="$(awk -v n="$PLAN_SIZE" '$2 != n {print $1 " (" $2 "/" n ")"}' "$plan_counts")"
[ -z "$partial" ] || fail "partially written plans (a batch must be all or nothing): $partial"

orphans="$(sqlite3 "$DB" 'SELECT count(*) FROM batches b WHERE NOT EXISTS (SELECT 1 FROM changes c WHERE c.batch_id = b.id);')"
[ "$orphans" -eq 0 ] || fail "$orphans batches without changes"

lienzo add note "Durabilidad" "after-crash check" >/dev/null || fail "the library does not accept writes after the crashes"

note_count="$(wc -l < "$acked_notes" | tr -d ' ')"
plan_count="$(wc -l < "$acked_plans" | tr -d ' ')"
live_count="$(wc -l < "$live_texts" | tr -d ' ')"
unacked=$(( live_count - note_count - plan_count * PLAN_SIZE - 1 ))
log "OK: $ROUNDS kill -9 rounds, $note_count acknowledged notes + $plan_count acknowledged plans ($((plan_count * PLAN_SIZE)) cards) all present; $unacked committed-but-unacknowledged cards; no partial batch"
trap - EXIT
cleanup
rm -rf "$WORK"
