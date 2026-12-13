#!/bin/bash
# CA10 round trip, Mac side (`make e2e-ipad`; docs/APP_NOTES.md «iPad tests»):
#
#   ca10-fixture.sh make  <lecturas CLI> <dir>   a synthetic PDF with a highlight, a sticky note and a sheet, exported
#                                                by the Mac CLI to <dir>/mac.lecturas (the iPad logic tests import it)
#   ca10-fixture.sh check <lecturas CLI> <dir>   the CLI imports the iPad's <dir>/pad.lecturas into a fresh library and
#                                                finds everything plus the bookmark added on the iPad
# Throwaway libraries under <dir> only.
set -euo pipefail
cmd="${1:-}"; cli="${2:-}"; dir="${3:-}"
[ -n "$cmd" ] && [ -x "$cli" ] && [ -d "$dir" ] || { echo "usage: $0 make|check <lecturas CLI> <dir>" >&2; exit 2; }
root="$(cd "$(dirname "$0")/../../.." && pwd)"

case "$cmd" in
	make)
		home="$dir/mac-home"
		python3 -I "$root/scripts/corpus/make-corpus.py" --out "$dir/corpus" --pdfs 1 --epubs 0 > /dev/null
		pdf="$(find "$dir/corpus" -name '*.pdf' | sort | head -1)"
		[ -n "$pdf" ] || { echo "ca10-fixture: no PDF generated" >&2; exit 1; }
		"$cli" add "$pdf" --home "$home" > /dev/null
		id="$("$cli" list --home "$home" --json | python3 -I -c 'import json,sys; d=json.load(sys.stdin); b=d["books"] if isinstance(d,dict) else d; print(b[0]["id"])')"
		"$cli" edit "$id" --title "Ida y vuelta CA10" --home "$home" > /dev/null
		"$cli" annotate highlight "$id" --page 1 --rect 72,72,200,20 --home "$home" > /dev/null
		"$cli" annotate sticky "$id" --page 1 --at 120,300 --text "Desde la Mac" --home "$home" > /dev/null
		"$cli" annotate sheet "$id" --page 1 --text "Hoja de la Mac" --home "$home" > /dev/null
		"$cli" export "$id" -o "$dir/mac.lecturas" --home "$home" > /dev/null
		test -s "$dir/mac.lecturas"
		;;
	check)
		test -s "$dir/pad.lecturas" || { echo "ca10-fixture: the iPad did not export pad.lecturas" >&2; exit 1; }
		home="$dir/cli-home"
		"$cli" import "$dir/pad.lecturas" --home "$home" > /dev/null
		"$cli" show "Ida y vuelta CA10" --home "$home" --json | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
s = json.dumps(d, ensure_ascii=False)
def n(key):
    for k in (key, key + "s"):
        v = d.get(k) if isinstance(d, dict) else None
        if isinstance(v, list): return len(v)
        if isinstance(d.get("annotations"), dict) and isinstance(d["annotations"].get(k), list): return len(d["annotations"][k])
    return None
assert "Desde la Mac" in s, "the sticky note is missing"
counts = {k: n(k) for k in ("highlight", "stickyNote", "bookmark", "sheet")}
missing = [k for k, v in counts.items() if not v]
assert not missing, "missing after the iPad round trip: %s (%s)" % (missing, counts)
print("CA10: the Mac CLI reads the iPad export: %s" % counts)
'
		;;
	*) echo "usage: $0 make|check <lecturas CLI> <dir>" >&2; exit 2 ;;
esac
