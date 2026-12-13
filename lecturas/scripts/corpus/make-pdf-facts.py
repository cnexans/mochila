#!/usr/bin/env python3
"""Synthetic first pages for conformance/pdf/facts.json (the import cover heuristic, docs/SPEC.md step 5 and
Implementation decisions «Cover heuristic», «Ink on Android»).

Six one-page PDFs, deterministic bytes, written to conformance/pdf/:
  photo-cover.pdf      a full-page photo, no text                       -> cover (image coverage)
  title-over-image.pdf a large image with a title and author on it      -> cover (image coverage, few letters)
  title-page.pdf       a text-only title page (title, author, publisher) -> no cover (little ink)
  scanned-page.pdf     a full-page scan with an invisible OCR layer      -> no cover (too many letters)
  blank.pdf            an empty page                                     -> no cover
  vector-cover.pdf     a designed cover drawn with vector shapes only    -> cover (ink)

Usage: python3 -I scripts/corpus/make-pdf-facts.py [out-dir]   (default: conformance/pdf next to this script)
"""
import os
import sys
import zlib

WORDS = ("lectura biblioteca capitulo pagina texto libro nota margen indice autor titulo palabra frase seccion "
         "historia ciencia teoria metodo analisis sistema").split()


class PDF:
    def __init__(self):
        self.objects = []

    def add(self, body):
        self.objects.append(body.encode("latin-1") if isinstance(body, str) else body)
        return len(self.objects)

    def stream(self, data, extra="", compress=True):
        if compress:
            data = zlib.compress(data, 9)
            extra += " /Filter /FlateDecode"
        return self.add(("<< /Length %d%s >>\nstream\n" % (len(data), extra)).encode("latin-1") + data + b"\nendstream")

    def bytes(self, root):
        out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for i, body in enumerate(self.objects, 1):
            offsets.append(len(out))
            out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(self.objects) + 1)
        for o in offsets:
            out += b"%010d 00000 n \n" % o
        out += b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(self.objects) + 1, root, xref)
        return bytes(out)


def photo(w, h):
    """A smooth, colourful synthetic photo (no near-white pixels)."""
    raw = bytearray()
    for y in range(h):
        for x in range(w):
            raw += bytes(((x * 5 + y * 2) % 200 + 20, (y * 3 + 40) % 200 + 20, (x * 2 + y * 4 + 90) % 200 + 20))
    return bytes(raw)


def page_pdf(ops, image=None, font=True):
    pdf = PDF()
    res = []
    if font:
        f = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        res.append("/Font << /F1 %d 0 R >>" % f)
    if image:
        w, h, data = image
        im = pdf.stream(data, " /Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8" % (w, h))
        res.append("/XObject << /Im1 %d 0 R >>" % im)
    content = pdf.stream("\n".join(ops).encode("latin-1"))
    pages_id = len(pdf.objects) + 2
    page = pdf.add("<< /Type /Page /Parent %d 0 R /MediaBox [0 0 595 842] /Resources << %s >> /Contents %d 0 R >>"
                   % (pages_id, " ".join(res), content))
    assert pdf.add("<< /Type /Pages /Kids [%d 0 R] /Count 1 >>" % page) == pages_id
    root = pdf.add("<< /Type /Catalog /Pages %d 0 R >>" % pages_id)
    return pdf.bytes(root)


def text(x, y, size, s, mode=0):
    return "BT /F1 %d Tf %d Tr %d %d Td (%s) Tj ET" % (size, mode, x, y, s)


def files():
    out = {}
    out["photo-cover.pdf"] = page_pdf(["q 595 0 0 842 0 0 cm /Im1 Do Q"], image=(48, 68, photo(48, 68)), font=False)
    out["title-over-image.pdf"] = page_pdf([
        "q 495 0 0 600 50 160 cm /Im1 Do Q",
        text(70, 720, 34, "El nombre del viento"),
        text(70, 120, 18, "Patrick Rothfuss"),
    ], image=(40, 48, photo(40, 48)))
    out["title-page.pdf"] = page_pdf([
        text(120, 620, 30, "Fundamentos de lectura"),
        text(200, 560, 16, "Ana Martinez Ruiz"),
        text(220, 120, 11, "Editorial Corpus, 2021"),
    ])
    lines = []
    for i in range(36):
        words = " ".join(WORDS[(i * 7 + k * 3) % len(WORDS)] for k in range(10))
        lines.append(text(50, 800 - i * 21, 11, words, mode=3))
    out["scanned-page.pdf"] = page_pdf(["q 595 0 0 842 0 0 cm /Im1 Do Q"] + lines, image=(42, 60, photo(42, 60)))
    out["blank.pdf"] = page_pdf([], font=False)
    out["vector-cover.pdf"] = page_pdf([
        "0.12 0.2 0.38 rg 0 0 595 842 re f",
        "0.93 0.55 0.2 rg 0 520 595 120 re f",
        "1 1 1 rg 297 300 m 420 300 l 297 470 l h f",
        "0.95 0.95 0.9 rg " + text(60, 560, 40, "ORBITA").replace("BT", "BT", 1),
        "0.95 0.95 0.9 rg " + text(60, 80, 16, "Laura Benitez"),
    ])
    return out


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    dest = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "..", "conformance", "pdf")
    os.makedirs(dest, exist_ok=True)
    for name, data in files().items():
        with open(os.path.join(dest, name), "wb") as f:
            f.write(data)
        print(name, len(data))


if __name__ == "__main__":
    main()
