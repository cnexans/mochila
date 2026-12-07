#!/usr/bin/env python3
"""Generates the `budget` HTTP fixtures: PDFs whose streams would inflate far past what a preview may decode
(review round 6 of link previews; docs/CORE_API.md § 15 "PDF budget").

Usage: python3 -I conformance/http/budget/generate.py   (rewrites this directory; deterministic, ~20 s)

Both cores judge a stream by its worst case (/Length × the largest expansion of each filter) and never decode one past
the budget (`PDFBudget` / `PdfBudget`), so every file here is read in milliseconds with a few MB:

- cmap-bomba.pdf: the page font's ToUnicode inflates to 64 MiB of spaces (worst case past 32 MiB): it is ignored (the
  simple font reads as windows-1252, so the first line is "Hola bomba") and the page is not rendered (drawing would
  decode it).
- contenido-doble.pdf: the content stream is FlateDecode twice over 1 GiB (worst case past 256 MiB): no text read, no
  render; the Info title is the title.
- formulario.pdf: a Form XObject draws with a font whose ToUnicode is a double-Flate bomb: the page text ("Portada",
  outside the form) is read, the page is not rendered.
- imagen-enorme.pdf: an image XObject declared 20000 × 20000 (400 M pixels, past 64 M): text read, no render.
- cmaps.pdf: five fonts whose CMaps are each 2.1 MiB: F1 maps "A" to "U" at its start; F2–F4 map it only past their
  first 2 MiB (never parsed: they decode "A" as nothing); F5 comes after 8 MiB of CMap text were parsed, so it reads as
  if it had no ToUnicode ("A"). First line "UA"; rendered (every CMap is within budget).
- cmap-indirecta.pdf: a normal CMap whose /Length is an indirect object (maps "A" to "Ñ"): first line "Ñandú" — the
  worst case reads indirect lengths.
- sample.pdf: Info title "sample" = the file name without ".pdf": junk, the first line "Sample PDF" wins.
- informe-anual.pdf: Info title "Informe anual" (not the file name "informe-anual"): kept.

Host: budget.test (a reserved test name): nothing here can reach a real server.
"""
import json
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
BASE = "https://budget.test"
MIB = 1 << 20


def deflate_repeated(byte, n, levels=1, prefix=b""):
    """zlib stream of `prefix` + `n` copies of `byte`, compressed `levels` times."""
    c = zlib.compressobj(9)
    chunk = byte * MIB
    parts = [c.compress(prefix)]
    left = n
    while left > 0:
        k = min(left, MIB)
        parts.append(c.compress(chunk[:k]))
        left -= k
    parts.append(c.flush())
    data = b"".join(parts)
    for _ in range(levels - 1):
        data = zlib.compress(data, 9)
    return data


def stream(dict_body, data):
    return b"<< " + dict_body + b" /Length " + str(len(data)).encode() + b" >>\nstream\n" + data + b"\nendstream"


def write_pdf(objects, info=None):
    """objects: list of bytes (object 1 = catalog); info: Info dictionary body or None."""
    if info is not None:
        objects = objects + [b"<< " + info + b" /Producer (Lienzo conformance) >>"]
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    trailer = f"<< /Size {len(objects) + 1} /Root 1 0 R".encode()
    if info is not None:
        trailer += f" /Info {len(objects)} 0 R".encode()
    out += b"trailer\n" + trailer + f" >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return bytes(out)


CATALOG = b"<< /Type /Catalog /Pages 2 0 R >>"
PAGES = b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"


def page(resources):
    return b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << " + resources + b" >> /Contents 4 0 R >>"


def text(s, font=b"F1", y=700):
    return b"BT /" + font + b" 24 Tf 72 " + str(y).encode() + b" Td (" + s + b") Tj ET"


def helvetica(extra=b""):
    return b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding" + extra + b" >>"


def cmap(body):
    return (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Lienzo def\n"
            b"1 begincodespacerange <00> <FF> endcodespacerange\n" + body + b"\nendcmap CMapName currentdict /CMap defineresource pop end end\n")


def bfchar(code, unicode_hex):
    return b"1 beginbfchar <" + code + b"> <" + unicode_hex + b"> endbfchar"


def cmap_bomba():
    tu = deflate_repeated(b" ", 64 * MIB)
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"", text(b"Hola bomba")),
                      helvetica(b" /ToUnicode 6 0 R"), stream(b"/Filter /FlateDecode", tu)])


def contenido_doble():
    # The text comes first: a reader that decoded the stream would find it.
    content = deflate_repeated(b" ", 1 << 30, levels=2, prefix=text(b"Texto oculto") + b"\n")
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"/Filter [/FlateDecode /FlateDecode]", content),
                      helvetica()], info=b"/Title (Informe doble)")


def formulario():
    tu = deflate_repeated(b" ", 1 << 30, levels=2)
    content = text(b"Portada") + b"\nq /Fm1 Do Q"
    form = text(b"Dentro del formulario", y=400)
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >> /XObject << /Fm1 6 0 R >>"), stream(b"", content),
                      helvetica(),
                      stream(b"/Type /XObject /Subtype /Form /BBox [0 0 612 792] /Resources << /Font << /F2 7 0 R >> >>", form.replace(b"/F1", b"/F2")),
                      helvetica(b" /ToUnicode 8 0 R"), stream(b"/Filter [/FlateDecode /FlateDecode]", tu)])


def imagen_enorme():
    content = text(b"Imagen enorme") + b"\nq 500 0 0 500 50 50 cm /Im1 Do Q"
    pixels = zlib.compress(b"\x80" * 4096, 9)
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >> /XObject << /Im1 6 0 R >>"), stream(b"", content), helvetica(),
                      stream(b"/Type /XObject /Subtype /Image /Width 20000 /Height 20000 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode", pixels)])


def cmaps():
    pad = b" " * (2 * MIB + 100 * 1024)
    first = cmap(bfchar(b"41", b"0055") + pad)
    late = cmap(pad + bfchar(b"41", b"0055"))
    content = b"BT /F1 24 Tf 72 700 Td (A) Tj /F2 24 Tf (A) Tj /F3 24 Tf (A) Tj /F4 24 Tf (A) Tj /F5 24 Tf (A) Tj ET"
    objects = [CATALOG, PAGES, page(b"/Font << /F1 5 0 R /F2 7 0 R /F3 9 0 R /F4 11 0 R /F5 13 0 R >>"), stream(b"", content)]
    for i, body in enumerate([first, late, late, late, late]):
        objects.append(helvetica(b" /ToUnicode " + str(6 + 2 * i).encode() + b" 0 R"))
        objects.append(stream(b"/Filter /FlateDecode", zlib.compress(body, 9)))
    return write_pdf(objects)


def cmap_indirecta():
    content = b"BT /F1 24 Tf 72 700 Td (A) Tj (and) Tj (B) Tj ET"
    # With a ToUnicode CMap, codes it does not map decode to nothing: "a", "n", "d" are mapped too.
    data = zlib.compress(cmap(b"5 beginbfchar <41> <00D1> <61> <0061> <6E> <006E> <64> <0064> <42> <00FA> endbfchar"), 9)
    tu = b"<< /Filter /FlateDecode /Length 7 0 R >>\nstream\n" + data + b"\nendstream"
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"", content), helvetica(b" /ToUnicode 6 0 R"), tu,
                      str(len(data)).encode()])


def titled(title, line):
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"", text(line)), helvetica()],
                     info=b"/Title (" + title + b")")


FILES = {
    "cmap-bomba.pdf": cmap_bomba,
    "contenido-doble.pdf": contenido_doble,
    "formulario.pdf": formulario,
    "imagen-enorme.pdf": imagen_enorme,
    "cmaps.pdf": cmaps,
    "cmap-indirecta.pdf": cmap_indirecta,
    "sample.pdf": lambda: titled(b"sample", b"Sample PDF"),
    "informe-anual.pdf": lambda: titled(b"Informe anual", b"Resumen del ejercicio"),
}


def main():
    exchanges = []
    for name, make in FILES.items():
        (HERE / name).write_bytes(make())
        exchanges.append({"url": f"{BASE}/{name}", "status": 200, "headers": {"content-type": "application/pdf"}, "body": name})
    exchanges.append({"url": f"{BASE}/favicon.ico", "status": 404, "headers": {"content-type": "text/html"}, "body": "404.html"})
    (HERE / "404.html").write_bytes(b"<!DOCTYPE html>\n<title>404</title>\n")
    doc = {"description": "PDFs past the decoding budget, and PDF titles that are the file name (generate.py)", "exchanges": exchanges}
    (HERE / "exchanges.json").write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
