#!/usr/bin/env bash
# Cross-app check (docs/SPEC.md «Libreta integration», CA8, CA14; `make e2e-libreta`): packages written by the real
# Lecturas CLI are received by the real Libreta CLI (../libreta) into one notebook per book that grows.
#
#   1. «Enviar notas» with 2 sheets            -> Libreta creates «Notas — <Título>» with 2 pages
#   2. «Enviar notas» again, nothing new        -> 0 added, 2 skipped (stable keys, D40)
#   3. a third sheet, «Enviar notas»            -> 1 added, 2 skipped
#   4. two more sheets (one with CLI ink)       -> 2 added, 3 skipped
#   5. «Enviar página actual» (p. 3 of the PDF) -> 1 page with the PDF page as background and the reference band text
#   6. the same page package again              -> 0 added, 1 skipped
#   7. «Enviar otra copia» of one sheet         -> 1 added (key + send id)
#   8. a sheet deleted in Lecturas, resend      -> 0 added (the deleted sheet is not re-sent, nothing is removed)
#   9. «Enviar notas» of a second book          -> a second notebook; the first is untouched
#
# Every library is temporary (LECTURAS_HOME, LIBRETA_HOME = mktemp -d); the user's libraries are never opened.
# Usage: scripts/e2e-libreta.sh [lecturas-cli] [libreta-cli]   (defaults: the debug builds, built first)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIBRETA_ROOT="$(cd "$ROOT/../libreta" && pwd)"
L="${1:-}"
B="${2:-}"
if [ -z "$L" ]; then
    (cd "$ROOT" && swift build --product lecturas > /dev/null)
    L="$ROOT/.build/debug/lecturas"
fi
if [ -z "$B" ]; then
    (cd "$LIBRETA_ROOT" && swift build --product libreta > /dev/null)
    B="$LIBRETA_ROOT/.build/debug/libreta"
fi

WORK="$(mktemp -d -t lecturas-e2e-libreta)"
trap 'rm -rf "$WORK"' EXIT
export LECTURAS_HOME="$WORK/lecturas-home" LIBRETA_HOME="$WORK/libreta-home"
mkdir -p "$LECTURAS_HOME" "$LIBRETA_HOME" "$WORK/out"

fail() { echo "e2e-libreta: FAIL: $*" >&2; exit 1; }
# json <file|-> <python expression over d>: prints the expression's value.
json() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]) if sys.argv[1] != "-" else sys.stdin); print(eval(sys.argv[2]))' "$@"; }

step=0
# receive <package> <created> <appended> <skipped>: the Libreta CLI imports it and reports exactly that.
receive() {
    local pkg="$1" created="$2" appended="$3" skipped="$4" out
    step=$((step + 1))
    out="$WORK/out/receive-$step.json"
    "$B" import "$pkg" --json > "$out" || fail "step $step: libreta import $pkg failed"
    local got
    got="$(json "$out" '"%s %d %d" % (str(d["received"]["created"]).lower(), d["received"]["appended"], d["received"]["skipped"])')"
    [ "$got" = "$created $appended $skipped" ] || fail "step $step: expected created/appended/skipped '$created $appended $skipped', got '$got'"
    echo "   step $step: created=$created appended=$appended skipped=$skipped  OK"
}

# notebook_pages <title>: the page count of the one notebook with that title (fails unless exactly one).
notebook_pages() {
    "$B" list --json > "$WORK/out/list.json"
    json "$WORK/out/list.json" '(lambda m: m[0]["pageCount"] if len(m) == 1 else "count=%d" % len(m))([n for n in d["notebooks"] if n["title"] == sys.argv[3]])' "$1"
}

notes() { # notes <book> <name> [extra export flags…]
    local book="$1" name="$2"; shift 2
    "$L" export "$book" --notes -o "$WORK/out/$name.libreta" "$@" --json > /dev/null || fail "lecturas export --notes ($name) failed"
    echo "$WORK/out/$name.libreta"
}

sheet() { # sheet <book> <page> <text>: prints the sheet's page id
    "$L" annotate sheet "$1" --page "$2" --text "$3" --json | json - 'd["sheet"]["pageId"]'
}

echo "== e2e-libreta: Lecturas CLI -> Libreta CLI ($WORK)"
"$L" add "$ROOT/conformance/reader/files/esquema.pdf" --json > "$WORK/out/add.json"
BOOK="$(json "$WORK/out/add.json" 'd["results"][0]["book"]["id"]')"
TITLE="$(json "$WORK/out/add.json" 'd["results"][0]["book"]["title"]')"
NB="Notas — $TITLE"

S1="$(sheet "$BOOK" 1 "Primera hoja")"
S2="$(sheet "$BOOK" 2 "Segunda hoja")"
receive "$(notes "$BOOK" n1)" true 2 0
[ "$(notebook_pages "$NB")" = 2 ] || fail "after the first send: «${NB}» has $(notebook_pages "$NB") pages, expected 2"
receive "$(notes "$BOOK" n2)" false 0 2
S3="$(sheet "$BOOK" 4 "Tercera hoja")"
receive "$(notes "$BOOK" n3)" false 1 2
[ "$(notebook_pages "$NB")" = 3 ] || fail "after the third sheet: $(notebook_pages "$NB") pages, expected 3"

# A sheet of random strokes (the CLI's ink) and a fourth text sheet.
"$L" annotate sheet "$BOOK" --page 4 --random 3 --seed 7 --json > /dev/null
S4="$(sheet "$BOOK" 5 "Cuarta hoja")"
receive "$(notes "$BOOK" n4)" false 2 3

"$L" export "$BOOK" --page 3 -o "$WORK/out/p3.libreta" --json > /dev/null || fail "lecturas export --page failed"
receive "$WORK/out/p3.libreta" false 1 0
PAGES="$(notebook_pages "$NB")"
[ "$PAGES" = 6 ] || fail "after the page: $PAGES pages, expected 6"
"$B" show "$NB" --page 6 --json > "$WORK/out/page.json"
REF="$(json "$WORK/out/page.json" '" | ".join((e.get("data") or {}).get("markdown", "") for e in d["elements"] if e.get("kind") == "text")')"
case "$REF" in "$TITLE · p. "*) echo "   reference band: «${REF}»  OK";; *) fail "the page has no reference text «$TITLE · p. …» (got «${REF}»)";; esac
"$B" show "$NB" --json | json - '[(p["background"] or {}).get("kind") for p in d["pages"]][5]' | grep -qx pdf || fail "the sent page has no PDF background"
receive "$WORK/out/p3.libreta" false 0 1

receive "$(notes "$BOOK" copy --sheet "$S1" --copy)" false 1 0
"$L" annotate delete "$S2" --json > /dev/null || fail "lecturas annotate delete $S2 failed"
receive "$(notes "$BOOK" n5)" false 0 4
[ "$(notebook_pages "$NB")" = 7 ] || fail "after the copy and the deletion: $(notebook_pages "$NB") pages, expected 7"

"$L" add "$ROOT/conformance/reader/files/muestra2.epub" --json > "$WORK/out/add2.json"
BOOK2="$(json "$WORK/out/add2.json" 'd["results"][0]["book"]["id"]')"
TITLE2="$(json "$WORK/out/add2.json" 'd["results"][0]["book"]["title"]')"
"$L" annotate sheet "$BOOK2" --spine 0 --text "Hoja del EPUB" --json > /dev/null
receive "$(notes "$BOOK2" e1)" true 1 0
[ "$(notebook_pages "Notas — $TITLE2")" = 1 ] || fail "the EPUB's notebook should have 1 page"
[ "$(notebook_pages "$NB")" = 7 ] || fail "the PDF's notebook changed after the EPUB's send"
: "$S3" "$S4"
echo "e2e-libreta: OK (one notebook per book that grows; skipped keys; the page with its reference band)"
