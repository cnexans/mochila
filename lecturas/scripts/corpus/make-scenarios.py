#!/usr/bin/env python3
"""Writes conformance/scenarios/: the synthetic inputs in files/ and the step lists of the library scenarios
(docs/SPEC.md «Tests and Make targets»; review round 2). Deterministic, stdlib only. The outputs (`out`) are recorded
from the Swift core with `LECTURAS_RECORD=1 swift test --filter LibraryScenarioTests`; this script keeps an existing
`out` when a step is unchanged, so rerunning it never drops recorded outputs.

files/
  sintexto.pdf             3 pages of «Hola mundo» only (< 20 letters each) → «Sin texto (escaneado)»
  contexto.pdf             2 pages of real text, Info /Title «Historia del agua», /Author «Bea Ruiz»
  Carla Gómez - Montañas (1999).pdf   no Info title: metadata from the file name
  largo.pdf                130 pages (length «Medio»), Info /Title «Física universitaria»
"""
import json
import os

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "conformance", "scenarios")


def pdf(pages, title=None, author=None):
    objs = []

    def add(s):
        objs.append(s if isinstance(s, bytes) else s.encode("latin-1"))
        return len(objs)

    font = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    pages_id = len(objs) + len(pages) * 2 + 1
    kids = []
    for lines in pages:
        ops, y = [], 780
        for l in lines:
            ops.append("BT /F1 11 Tf 50 %d Td (%s) Tj ET" % (y, l.replace("(", "").replace(")", "")))
            y -= 18
        body = "\n".join(ops).encode("cp1252")
        c = add(b"<< /Length %d >>\nstream\n" % len(body) + body + b"\nendstream")
        kids.append(add("<< /Type /Page /Parent %d 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>" % (pages_id, font, c)))
    assert add("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % k for k in kids), len(kids))) == pages_id
    root = add("<< /Type /Catalog /Pages %d 0 R >>" % pages_id)

    def s(t):
        return "<FEFF" + "".join("%04X" % ord(ch) for ch in t) + ">"

    info = "/Producer (scenarios)" + (" /Title " + s(title) if title else "") + (" /Author " + s(author) if author else "")
    info_id = add("<< %s >>" % info)
    out = bytearray(b"%PDF-1.7\n")
    offsets = []
    for i, o in enumerate(objs):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offsets:
        out += b"%010d 00000 n \n" % o
    out += b"trailer\n<< /Size %d /Root %d 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, root, info_id, xref)
    return bytes(out)


WORDS = ["historia", "lectura", "montaña", "otoño", "ciudad", "tiempo", "libro", "palabra", "mundo", "camino", "agua", "noche"]


def text_pages(n, extra=None):
    out = []
    for p in range(1, n + 1):
        lines = ["Pagina %d" % p] + [" ".join(WORDS[(p * 7 + l * 3 + k) % len(WORDS)] for k in range(9)) for l in range(12)]
        if extra and p in extra:
            lines.append(extra[p])
        out.append(lines)
    return out


FILES = {
    "sintexto.pdf": pdf([["Hola mundo"], ["Hola mundo"], ["Hola"]], title="Escaneo de prueba", author="Ana Paz"),
    "contexto.pdf": pdf(text_pages(2, {1: "Hola mundo, este libro tiene texto de verdad", 2: "Física y química del agua"}),
                        title="Historia del agua", author="Bea Ruiz"),
    "Carla Gómez - Montañas (1999).pdf": pdf(text_pages(3, {3: "La montaña al final del camino"})),
    "largo.pdf": pdf(text_pages(130, {77: "Fuerza y movimiento en el plano inclinado"}), title="Física universitaria",
                     author="Francis Sears; Mark Zemansky"),
}

ALL = ["scenarios/files/sintexto.pdf", "scenarios/files/contexto.pdf", "scenarios/files/Carla Gómez - Montañas (1999).pdf",
       "scenarios/files/largo.pdf"]

SCENARIOS = {
    "import": [
        {"op": "import", "files": ["files/basic.pdf", "reader/files/muestra3.epub"]},
        {"op": "import", "files": ["files/basic.pdf"]},
        {"op": "import", "files": ["hostile/no-es-libro.pdf", "hostile/cifrado.pdf"]},
        {"op": "categories"},
        {"op": "import", "files": ["scenarios/files/contexto.pdf"], "category": "Apuntes", "tags": ["Física", "física ", "Química"]},
        {"op": "category.create", "name": "Apuntes"},
        {"op": "import", "files": ["scenarios/files/contexto.pdf", "scenarios/files/largo.pdf"], "category": "Apuntes", "tags": ["Física", "física ", "Química"]},
        {"op": "tags"},
        {"op": "list", "sort": "titulo"},
    ],
    "naming": [
        {"op": "import", "files": ["scenarios/files/Carla Gómez - Montañas (1999).pdf", "scenarios/files/contexto.pdf"]},
        {"op": "list", "sort": "titulo"},
        {"op": "edit", "book": "Montañas", "title": "Montañas altas", "author": "Carla Gómez; Pía Ruiz", "year": 2001},
        {"op": "edit", "book": "Historia del agua", "title": "  ", "isbn": "978-84-376-0494-7"},
        {"op": "edit", "book": "Historia del agua", "isbn": "123", "clearYear": True, "language": "es"},
        {"op": "edit", "book": "Historia del agua", "year": 99999},
        {"op": "edit", "book": "Historia del agua", "title": "Montañas altas", "author": "Carla Gómez; Pía Ruiz", "year": 2001},
        {"op": "list", "sort": "agregado"},
    ],
    "tags": [
        {"op": "import", "files": ALL},
        {"op": "apply", "books": ["Historia del agua", "Física universitaria"], "addTags": ["Física", "Ciencia"]},
        {"op": "edit", "book": "Montañas", "addTags": ["Viajes", "ciencia"]},
        {"op": "tags"},
        {"op": "tag.create", "name": "  Para   leer  "},
        {"op": "tag.create", "name": ""},
        {"op": "tag.rename", "from": "ciencia", "to": "física"},
        {"op": "tag.rename", "from": "ciencia", "to": "Física", "merge": True},
        {"op": "tag.rename", "from": "viajes", "to": "Viajes largos"},
        {"op": "tag.delete", "name": "Viajes largos"},
        {"op": "tag.delete", "name": "nada"},
        {"op": "tag.deleteUnused"},
        {"op": "apply", "books": ["Física universitaria"], "removeTags": ["física"]},
        {"op": "tags"},
        {"op": "list", "sort": "titulo"},
    ],
    "categories": [
        {"op": "import", "files": ALL},
        {"op": "categories"},
        {"op": "category.create", "name": "  Física  "},
        {"op": "category.create", "name": "física"},
        {"op": "category.create", "name": "Libros"},
        {"op": "apply", "books": ["Historia del agua", "Física universitaria"], "category": "física"},
        {"op": "category.rename", "from": "Física", "to": "Ciencias"},
        {"op": "category.rename", "from": "libros", "to": "Novelas"},
        {"op": "category.rename", "from": "Ciencias", "to": "Apuntes"},
        {"op": "categories"},
        {"op": "category.delete", "name": "Ciencias"},
        {"op": "category.delete", "name": "libros"},
        {"op": "categories"},
        {"op": "list", "sort": "titulo"},
    ],
    "filters": [
        {"op": "import", "files": ALL + ["files/basic.pdf", "reader/files/muestra3.epub"]},
        {"op": "category.create", "name": "Ciencias"},
        {"op": "apply", "books": ["Historia del agua", "Física universitaria"], "category": "Ciencias", "addTags": ["Física"]},
        {"op": "apply", "books": ["Física universitaria"], "addTags": ["Mecánica"]},
        {"op": "edit", "book": "Libro básico", "category": "apuntes", "year": 1950},
        {"op": "list"},
        {"op": "list", "sort": "titulo", "reverse": True},
        {"op": "list", "sort": "autor"},
        {"op": "list", "sort": "anio"},
        {"op": "list", "sort": "paginas"},
        {"op": "list", "sort": "titulo", "categories": ["Ciencias"]},
        {"op": "list", "sort": "titulo", "categories": ["Ciencias", "apuntes"]},
        {"op": "list", "sort": "titulo", "lengths": ["medio"]},
        {"op": "list", "sort": "titulo", "lengths": ["corto"], "tags": ["física"]},
        {"op": "list", "sort": "titulo", "tags": ["física", "Mecánica"]},
        {"op": "list", "sort": "titulo", "limit": 2},
        {"op": "facets"},
        {"op": "facets", "categories": ["Ciencias"]},
        {"op": "delete", "books": ["Libro básico"]},
        {"op": "list", "sort": "titulo"},
        {"op": "restore", "books": ["Libro básico"]},
        {"op": "delete", "books": ["Montañas"]},
        {"op": "purge"},
        {"op": "list", "sort": "titulo"},
    ],
    "search": [
        {"op": "import", "files": ALL + ["files/basic.pdf"]},
        {"op": "index"},
        {"op": "search", "q": "agua"},
        {"op": "search", "q": "\"del agua\""},
        {"op": "search", "q": "Fí"},
        {"op": "search", "q": "fisica"},
        {"op": "search", "q": "montaña camino"},
        {"op": "search", "q": "plano inclinado"},
        {"op": "search", "q": "Gómez"},
        {"op": "search", "q": "agua", "categories": ["libros"], "lengths": ["corto"]},
        {"op": "search", "q": "agua", "book": "Física universitaria"},
        {"op": "search", "q": "zzz"},
        {"op": "search", "q": "  "},
        {"op": "delete", "books": ["Historia del agua"]},
        {"op": "search", "q": "agua"},
        # Round 3: typographic quotes make a phrase; EPUB text hits carry their chapter.
        {"op": "import", "files": ["reader/files/muestra3.epub"]},
        {"op": "index"},
        {"op": "search", "q": "«campo eléctrico»"},
        {"op": "search", "q": "“eléctrico campo”"},
        {"op": "search", "q": "travesía «río al amanecer»"},
        {"op": "search", "q": "tormenta"},
    ],
    "cli_refs": [
        {"op": "import", "files": ALL + ["files/basic.pdf", "reader/files/muestra3.epub"]},
        {"op": "ref", "idOf": "Historia del agua"},
        {"op": "ref", "idOf": "Historia del agua", "prefix": 4},
        {"op": "ref", "idOf": "Historia del agua", "prefix": 3},
        {"op": "ref", "q": "historia del agua"},
        {"op": "ref", "q": "  HISTORIA   del AGUA "},
        {"op": "ref", "q": "fisica"},
        {"op": "ref", "q": "agua bea"},
        {"op": "ref", "q": "ruiz historia"},
        {"op": "ref", "q": "gómez"},
        {"op": "ref", "q": "a"},
        {"op": "ref", "q": "nada de nada"},
        {"op": "ref", "q": "   "},
        {"op": "edit", "book": "Escaneo de prueba", "title": "Historia del agua"},
        {"op": "ref", "q": "Historia del agua"},
        {"op": "delete", "books": ["Física universitaria"]},
        {"op": "ref", "q": "física"},
        {"op": "ref", "idOf": "Física universitaria"},
    ],
    "indexing": [
        {"op": "import", "files": ["scenarios/files/sintexto.pdf", "scenarios/files/contexto.pdf", "files/basic.pdf"]},
        {"op": "list", "sort": "titulo"},
        {"op": "search", "q": "Hola mundo"},
        {"op": "index"},
        {"op": "list", "sort": "titulo"},
        {"op": "search", "q": "Hola mundo"},
        {"op": "search", "q": "\"hola mundo\""},
        {"op": "search", "q": "Hola", "book": "Escaneo de prueba"},
        {"op": "search", "q": "Escaneo"},
        {"op": "index"},
    ],
}


def main():
    files = os.path.join(ROOT, "files")
    os.makedirs(files, exist_ok=True)
    for name, data in FILES.items():
        with open(os.path.join(files, name), "wb") as f:
            f.write(data)
    for name, steps in SCENARIOS.items():
        path = os.path.join(ROOT, name + ".json")
        old = []
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                old = json.load(f).get("steps", [])
        lines = []
        for i, do in enumerate(steps):
            step = {"do": do}
            if i < len(old) and old[i].get("do") == do and "out" in old[i]:
                step["out"] = old[i]["out"]
            lines.append("  " + json.dumps(step, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
        with open(path, "w", encoding="utf-8") as f:
            f.write('{"steps": [\n' + ",\n".join(lines) + "\n]}\n")


if __name__ == "__main__":
    main()
