#!/usr/bin/env bash
# Network guard (docs/SPEC.md D51, CA9): builds netguard.dylib, then
#   netguard.sh selftest           a program calling connect() to 127.0.0.1 must abort under the guard
#   netguard.sh run <cmd…>         runs <cmd> with the guard loaded; fails if the marker is missing (guard not loaded)
#   netguard.sh cli                guarded run of the lecturas CLI over a synthetic library (add, index, search,
#                                  export, import, cover, check): zero network
# Temporary libraries only (LECTURAS_HOME = mktemp -d).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${NETGUARD_BUILD:-$ROOT/.build/netguard}"
mkdir -p "$OUT"
DYLIB="$OUT/netguard.dylib"
if [ ! -f "$DYLIB" ] || [ "$ROOT/scripts/netguard/netguard.c" -nt "$DYLIB" ]; then
    clang -dynamiclib -O2 -o "$DYLIB" "$ROOT/scripts/netguard/netguard.c"
fi

guarded() {
    local marker; marker="$(mktemp -t netguard-marker)"; rm -f "$marker"
    local status=0
    NETGUARD_MARKER="$marker" DYLD_INSERT_LIBRARIES="$DYLIB" "$@" || status=$?
    if [ ! -s "$marker" ]; then echo "netguard: el guardia no se cargó en: $*" >&2; rm -f "$marker"; return 90; fi
    rm -f "$marker"
    return $status
}

case "${1:-}" in
selftest)
    clang -O0 -o "$OUT/selftest" "$ROOT/scripts/netguard/selftest.c"
    if guarded "$OUT/selftest" >/dev/null 2>&1; then echo "netguard selftest: FAIL (connect no abortó)" >&2; exit 1; fi
    status=0; guarded "$OUT/selftest" >/dev/null 2>&1 || status=$?
    [ "$status" -ne 90 ] || { echo "netguard selftest: FAIL (marker)" >&2; exit 1; }
    echo "netguard selftest: OK"
    ;;
run)
    shift; guarded "$@"
    ;;
cli)
    BIN="${LECTURAS_BIN:-}"
    if [ -z "$BIN" ]; then (cd "$ROOT" && swift build --product lecturas >/dev/null); BIN="$ROOT/.build/debug/lecturas"; fi
    work="$(mktemp -d -t lecturas-netguard)"; trap 'rm -rf "$work"' EXIT
    export LECTURAS_HOME="$work/home" LIBRETA_HOME="$work/libreta"
    python3 -I "$ROOT/scripts/corpus/make-corpus.py" --out "$work/corpus" --pdfs 6 --epubs 3 --hostile >/dev/null
    guarded "$BIN" add "$work/corpus/pdf" "$work/corpus/epub" --json >/dev/null
    guarded "$BIN" add "$work/corpus/hostile" --json >/dev/null || [ $? -eq 7 ]
    id="$(guarded "$BIN" list --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["books"][0]["id"])')"
    guarded "$BIN" search historia --json >/dev/null
    guarded "$BIN" cover "$id" --color verde --json >/dev/null
    guarded "$BIN" export "$id" -o "$work/x.lecturas" --json >/dev/null
    LECTURAS_HOME="$work/other" guarded "$BIN" import "$work/x.lecturas" --json >/dev/null
    guarded "$BIN" index --all --json >/dev/null
    guarded "$BIN" check --json >/dev/null
    echo "netguard cli: OK (sin conexiones de red)"
    ;;
*) echo "uso: netguard.sh selftest|run <cmd…>|cli" >&2; exit 2 ;;
esac
