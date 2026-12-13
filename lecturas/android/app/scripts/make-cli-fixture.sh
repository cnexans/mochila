#!/bin/bash
# CA8, Mac -> Android: a book of the synthetic corpus loaded with the Swift CLI in a throwaway library, with every kind
# of annotation (highlights with a note, a rectangle, a bookmark, a sticky note, marker strokes, a notes sheet with ink
# and text, progress, edited data and tags), exported as .lecturas to $1. CrossPlatformTest imports it on the emulator
# and exports it back; `make e2e-android` then checks that export with the CLI.
#   LECTURAS_CLI=path/to/lecturas app/scripts/make-cli-fixture.sh out.lecturas
set -euo pipefail
out="${1:?usage: make-cli-fixture.sh OUT.lecturas}"
cli="${LECTURAS_CLI:?LECTURAS_CLI must point at the lecturas CLI}"
root="$(cd "$(dirname "$0")/../../.." && pwd)"
home="$(mktemp -d -t lecturas-cli-fixture)"
trap 'rm -rf "$home"' EXIT
export LECTURAS_HOME="$home"
"$cli" add "$root/conformance/reader/files/esquema.pdf" >/dev/null
book="$("$cli" list --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); b=d["books"] if isinstance(d,dict) else d; print(b[0]["id"])')"
"$cli" index "$book" >/dev/null
"$cli" edit "$book" --title "Esquema desde la Mac" --author "Ada Prueba" --year 2024 --add-tag física --add-tag "para releer" >/dev/null
"$cli" annotate highlight "$book" --page 1 --text "Este libro de prueba" --color yellow --note "Empezar por acá" >/dev/null
"$cli" annotate highlight "$book" --page 4 --rect 72,90,200,30 --color blue >/dev/null
"$cli" annotate bookmark "$book" --page 3 --name "Introducción" >/dev/null
"$cli" annotate sticky "$book" --page 3 --at 300,400 --text "¿Unidades?" --color pink >/dev/null
"$cli" annotate marker "$book" --page 5 --random 2 --seed 7 >/dev/null
"$cli" annotate sheet "$book" --page 4 --text "Resumen del método" --random 2 --seed 3 >/dev/null
"$cli" annotate progress "$book" --page 4 >/dev/null
mkdir -p "$(dirname "$out")"
rm -f "$out"
"$cli" export "$book" -o "$out" >/dev/null
echo "$out"
