#!/usr/bin/env bash
# Performance, core + CLI (docs/SPEC.md «Performance budgets», D50). Builds the release CLI, generates a synthetic
# library (PERF_BOOKS PDFs + 2 EPUBs + the long EPUB of 24 chapters × 8 fragment-linked sections, the shape whose
# outline made the seed-wst search slow in round 4, + the 1000-page PDF), and measures:
#   import rate (copy + metadata + cover, --index later), files/s      ≥ PERF_IMPORT_MIN (default 10)
#   text indexing, pages/s                                             ≥ PERF_INDEX_MIN  (default 150)
#   search (metadata + first 50 text hits + capped counts), the 20 most frequent words, 1-, 2-, 3-letter inputs and
#   selective queries: median CLI wall time minus the median `version` startup ≤ PERF_SEARCH_MAX_MS (default 200)
#   list with a sort and a filter (filter/sort change) ≤ PERF_LIST_MAX_MS (default 50, startup subtracted)
# PERF_BOOKS defaults to the SPEC's 500 (CA16; ~75 000 indexed pages, about 90 s); smaller values only for quick checks.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOKS="${PERF_BOOKS:-500}"
log() { printf '[perf] %s\n' "$*"; }
fail() { printf '[perf] FAIL: %s\n' "$*" >&2; exit 1; }
if [ -z "${LECTURAS_BIN:-}" ]; then
    log "building the CLI (release)"
    (cd "$ROOT" && swift build -c release --product lecturas >/dev/null)
    LECTURAS_BIN="$(cd "$ROOT" && swift build -c release --show-bin-path)/lecturas"
fi
WORK="$(mktemp -d -t lecturas-perf)"; trap 'rm -rf "$WORK"' EXIT
export LECTURAS_HOME="$WORK/home" LIBRETA_HOME="$WORK/libreta"
log "corpus ($BOOKS PDFs + 2 EPUBs + the long EPUB + 1000-page PDF)"
python3 -I "$ROOT/scripts/corpus/make-corpus.py" --out "$WORK/corpus" --pdfs "$BOOKS" --epubs 2 --big --long-epub --seed 5 >/dev/null
now_ms() { python3 -I -c 'import time; print(int(time.time()*1000))'; }
t0=$(now_ms)
"$LECTURAS_BIN" add "$WORK/corpus/pdf" "$WORK/corpus/epub" --index later --json >"$WORK/add.json"
t1=$(now_ms)
n=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["added"])' "$WORK/add.json")
rate=$(python3 -I -c "print(round($n*1000/max(1,$t1-$t0),1))")
log "import: $n files in $((t1 - t0)) ms = $rate files/s"
"$LECTURAS_BIN" index --all --json >"$WORK/index.json"
t2=$(now_ms)
pages=$(sqlite3 "$LECTURAS_HOME/lecturas.db" "SELECT COALESCE(SUM(text_units_done),0) FROM books")
prate=$(python3 -I -c "print(round($pages*1000/max(1,$t2-$t1)))")
log "index: $pages units in $((t2 - t1)) ms = $prate pages/s"
median() { sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }
timeit() { local s e; s=$(now_ms); "$@" >/dev/null; e=$(now_ms); echo $((e - s)); }
startup=$(for i in 1 2 3 4 5; do timeit "$LECTURAS_BIN" version --json; done | median)
queries=(la de que el en y los se del las un por con una para es historia sistema montaña "tiempo noche" ñandú "isbn" a de his sis xyzzy)
worst=0
for q in "${queries[@]}"; do
    t=$(for i in 1 2 3; do timeit "$LECTURAS_BIN" search "$q" --limit 50 --json; done | median)
    net=$((t - startup)); [ $net -gt $worst ] && worst=$net
done
log "search: worst median $worst ms over ${#queries[@]} queries (startup $startup ms subtracted)"
lt=$(for i in 1 2 3; do timeit "$LECTURAS_BIN" list --sort titulo --length largo --json; done | median)
lnet=$((lt - startup))
log "list (sort + filter): $lnet ms"
python3 -I -c "import sys; sys.exit(0 if $rate >= ${PERF_IMPORT_MIN:-10} else 1)" || fail "import rate $rate < ${PERF_IMPORT_MIN:-10} files/s"
[ "$prate" -ge "${PERF_INDEX_MIN:-150}" ] || fail "indexing $prate < ${PERF_INDEX_MIN:-150} pages/s"
[ "$worst" -le "${PERF_SEARCH_MAX_MS:-200}" ] || fail "search $worst ms > ${PERF_SEARCH_MAX_MS:-200} ms"
[ "$lnet" -le "${PERF_LIST_MAX_MS:-50}" ] || fail "list $lnet ms > ${PERF_LIST_MAX_MS:-50} ms"
log "OK"
