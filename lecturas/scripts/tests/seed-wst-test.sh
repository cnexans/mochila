#!/usr/bin/env bash
# Self-test of seed-wst (part of `make make-check`): runs scripts/seed-wst.py against a synthetic fake wst library
# built here in a temp dir (never the real ~/wst-mirror) and checks counts, mapping, covers and that the fake library
# was not modified.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d -t lecturas-seed-test)"
trap 'rm -rf "$tmp"' EXIT
wst="$tmp/wst/library"
mkdir -p "$wst/books" "$wst/papers" "$wst/.covers"
python3 -I "$ROOT/scripts/corpus/make-corpus.py" --out "$tmp/corpus" --pdfs 4 --epubs 1 >/dev/null
cp "$tmp/corpus/pdf/libro-01.pdf" "$wst/books/Uno.pdf"
cp "$tmp/corpus/pdf/libro-02.pdf" "$wst/books/Dos.pdf"
cp "$tmp/corpus/pdf/libro-03.pdf" "$wst/papers/Tres.pdf"
cp "$tmp/corpus/epub/libro-01.epub" "$wst/books/Cuatro.epub"
python3 -I - "$wst" <<'PY'
import sqlite3, sys, struct, zlib
wst = sys.argv[1]
con = sqlite3.connect(wst + "/wst.db")
con.execute("CREATE TABLE documents (id INTEGER PRIMARY KEY, title TEXT, author TEXT, doc_type TEXT, year INTEGER, publisher TEXT, isbn TEXT, language TEXT, tags TEXT, topics TEXT, subject TEXT, file_path TEXT)")
rows = [(1, "Primer libro", "Ana López", "book", 2001, "Ed", "978-84-376-0494-7", "es", '["álgebra", "Algebra"]', '["Matemática"]', "Ciencia", "books/Uno.pdf"),
        (2, "Segundo", "Bea Paz; Ceci Ruiz", "book", None, None, "no tiene", "Español", None, None, None, "books/Dos.pdf"),
        (3, "Paper tres", "Dani Sol", "paper", 1999, None, "", "en", "[]", "[]", "", "papers/Tres.pdf"),
        (4, "Novela cuatro", "Eva Mar", "guide-theory", 1900, None, None, "es", None, None, None, "books/Cuatro.epub"),
        (5, "Falta", "X", "book", None, None, None, None, None, None, None, "books/no-existe.pdf")]
con.executemany("INSERT INTO documents VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", rows)
con.commit()
def png():
    raw = b"".join(b"\x00" + b"\xb5\x53\x2f" * 8 for _ in range(12))
    c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 8, 12, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(raw)) + c(b"IEND", b"")
open(wst + "/.covers/1.jpg", "wb").write(png())
PY
if [ -z "${LECTURAS_BIN:-}" ]; then
    (cd "$ROOT" && swift build --product lecturas >/dev/null)
    LECTURAS_BIN="$ROOT/.build/debug/lecturas"
fi
before="$(cd "$wst" && find . -type f -exec stat -f '%N %z %m' {} + | sort)"
out="$(WST_LIBRARY="$wst" SEED_HOME="$tmp/seed" LECTURAS_BIN="$LECTURAS_BIN" python3 -I "$ROOT/scripts/seed-wst.py" 2>"$tmp/err")"
after="$(cd "$wst" && find . -type f -exec stat -f '%N %z %m' {} + | sort)"
fail() { echo "seed-wst-test: FAIL: $*" >&2; cat "$tmp/err" >&2; echo "$out" >&2; exit 1; }
[ "$before" = "$after" ] || fail "the fake wst library changed"
summary="$(head -1 <<<"$out")"
python3 -I - "$summary" <<'PY' || fail "counts"
import json, sys
s = json.loads(sys.argv[1])
assert s["rows"] == 5 and s["added"] == 4 and s["missing"] == 1 and s["edited"] == 4 and s["covers"] == 1, s
assert s["wstUnchanged"] is True
PY
list="$("$LECTURAS_BIN" list --home "$tmp/seed" --json)"
python3 -I - "$list" <<'PY' || fail "library contents"
import json, sys
books = {b["title"]: b for b in json.loads(sys.argv[1])["books"]}
assert set(books) == {"Primer libro", "Segundo", "Paper tres", "Novela cuatro"}, books.keys()
b = books["Primer libro"]
assert b["isbn"] == "9788437604947" and b["year"] == 2001 and b["category"]["name"] == "Libros", b
assert b["tags"] == ["Matemática", "Ciencia", "álgebra"], b["tags"]
assert b["cover"]["source"] == "image"
assert books["Paper tres"]["category"]["name"] == "Papers"
assert books["Novela cuatro"]["category"]["name"] == "Guías teóricas" and books["Novela cuatro"]["format"] == "epub"
assert books["Segundo"]["language"] == "" and books["Segundo"]["isbn"] == ""
assert all(x["text"] in ("done", "none") for x in books.values()), [x["text"] for x in books.values()]
PY
# Refusals: SEED_HOME inside the wst library.
if WST_LIBRARY="$wst" SEED_HOME="$wst/x" LECTURAS_BIN="$LECTURAS_BIN" python3 -I "$ROOT/scripts/seed-wst.py" >/dev/null 2>&1; then fail "accepted a SEED_HOME inside WST_LIBRARY"; fi
[ ! -e "$wst/x" ] || fail "created a directory inside WST_LIBRARY"
echo "seed-wst-test: OK"
