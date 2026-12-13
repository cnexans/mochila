#!/usr/bin/env bash
# Durability (docs/SPEC.md «Tests and Make targets» e2e-durability): kill -9 during `lecturas add` (copy, commit) and
# during writes (edit, progress, index) never corrupts the library, never leaves a half-loaded book and keeps every
# acknowledged book.
#
# For ROUNDS rounds, a loop of CLI writes runs against a temporary LECTURAS_HOME and is killed with kill -9 at a random
# moment. Afterwards: integrity_check ok, foreign keys ok; every book the CLI acknowledged (exit 0, id printed) is
# listed and its file exists with the right size; `check --repair` leaves `check` clean (crash leftovers in tmp/ and
# books/ are the only allowed findings, and repair removes them); the library still accepts writes.
#
# Usage: scripts/durability.sh   (ROUNDS=8 MIN_MS=200 MAX_MS=1500; LECTURAS_BIN to reuse a binary). Bash 3.2.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUNDS="${ROUNDS:-8}"; MIN_MS="${MIN_MS:-200}"; MAX_MS="${MAX_MS:-1500}"
ARTIFACTS="${ARTIFACTS:-$ROOT/e2e-artifacts/durability}"
log() { printf '[durability] %s\n' "$*"; }
command -v sqlite3 >/dev/null || { echo "sqlite3 is required" >&2; exit 1; }
if [ -z "${LECTURAS_BIN:-}" ]; then
    log "building the CLI"; (cd "$ROOT" && swift build --product lecturas >/dev/null); LECTURAS_BIN="$ROOT/.build/debug/lecturas"
fi
WORK="$(mktemp -d -t lecturas-durability)"
export LECTURAS_HOME="$WORK/home" LIBRETA_HOME="$WORK/libreta"
ACK="$WORK/acknowledged.txt"; : >"$ACK"
fail() { log "FAIL: $*"; mkdir -p "$ARTIFACTS"; cp -R "$WORK" "$ARTIFACTS/" 2>/dev/null || true; exit 1; }
trap 'rm -rf "$WORK"' EXIT
log "corpus"
python3 -I "$ROOT/scripts/corpus/make-corpus.py" --out "$WORK/corpus" --pdfs 40 --epubs 6 --seed 11 >/dev/null
files=("$WORK"/corpus/pdf/*.pdf "$WORK"/corpus/epub/*.epub)
writer() {
    local i=0
    for f in "${files[@]}"; do
        out="$("$LECTURAS_BIN" add "$f" --index later --json 2>/dev/null)" || continue
        id="$(printf '%s' "$out" | python3 -I -c 'import json,sys; r=json.load(sys.stdin)["results"][0]; print(r["book"]["id"] if r["status"]=="added" else "")')"
        if [ -n "$id" ]; then
            size="$(stat -f %z "$f")"
            echo "$id $size" >>"$ACK"
            "$LECTURAS_BIN" edit "$id" --title "Libro $i $RANDOM" --year $((1900 + i)) --add-tag "t$((i % 5))" --json >/dev/null 2>&1 || true
            "$LECTURAS_BIN" annotate progress "$id" --page 1 --json >/dev/null 2>&1 || true
        fi
        i=$((i + 1))
        [ $((i % 4)) -eq 0 ] && { "$LECTURAS_BIN" index --all --json >/dev/null 2>&1 || true; }
    done
}
for round in $(seq 1 "$ROUNDS"); do
    writer &
    pid=$!
    ms=$((MIN_MS + RANDOM % (MAX_MS - MIN_MS + 1)))
    sleep "$(printf '%d.%03d' $((ms / 1000)) $((ms % 1000)))"
    pkill -9 -P "$pid" 2>/dev/null || true
    kill -9 "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    db="$LECTURAS_HOME/lecturas.db"
    [ -f "$db" ] || continue
    [ "$(sqlite3 "$db" 'PRAGMA integrity_check')" = "ok" ] || fail "round $round: integrity_check"
    [ -z "$(sqlite3 "$db" 'PRAGMA foreign_key_check')" ] || fail "round $round: foreign keys"
    while read -r id size; do
        name="$(sqlite3 "$db" "SELECT f.file_name FROM books b JOIN files f ON f.sha256 = b.file_sha256 WHERE b.id = '$id'")"
        [ -n "$name" ] || fail "round $round: acknowledged book $id missing"
        [ "$(stat -f %z "$LECTURAS_HOME/books/$name")" = "$size" ] || fail "round $round: file of $id has the wrong size"
    done <"$ACK"
    "$LECTURAS_BIN" check --repair --json >/dev/null 2>&1 || true
    "$LECTURAS_BIN" check --json >"$WORK/check.json" 2>&1 || {
        python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1]))["problems"]; bad=[x for x in p if x["kind"] not in ("stale-claim",)]; sys.exit(1 if bad else 0)' "$WORK/check.json" \
            || fail "round $round: check after repair: $(cat "$WORK/check.json")"
    }
    log "round $round: ok ($(wc -l <"$ACK" | tr -d ' ') acknowledged)"
    # Rotate files so later rounds keep adding (duplicates are skipped).
    files=("${files[@]:4}" "${files[@]:0:4}")
done
"$LECTURAS_BIN" index --all --json >/dev/null || fail "index after crashes"
"$LECTURAS_BIN" check --json >/dev/null || fail "final check"
log "OK ($ROUNDS rounds, $(wc -l <"$ACK" | tr -d ' ') books acknowledged)"
