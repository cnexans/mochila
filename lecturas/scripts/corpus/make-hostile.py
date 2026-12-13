#!/usr/bin/env python3
"""The hostile corpus of conformance/hostile/ (docs/SPEC.md «Security», CA15), run by both cores.

Writes small, deterministic hostile inputs (standard library only; same bytes on every run) next to the recorded
expectations in conformance/hostile/expected.json, which the Swift runner records (`LECTURAS_RECORD=1 swift test
--filter ConformanceTests/testHostile`) and the Kotlin runner checks. Each file is imported into a fresh temporary
library (`.lecturas` files through the archive import) within its time budget.

  bomba-mentirosa.epub    the only chapter is 900 KB of text whose zip headers say 1 000 bytes (lying sizes)
  bomba-ratio.epub        the package document inflates more than 100:1 (3 MB of zeros)
  crc.epub                the only chapter has a wrong CRC-32
  duplicados-nfc.epub     two entries whose names differ only in Unicode normalization
  duplicados-mayusculas.epub  two entries whose names differ only in case
  traversal.epub          an entry named «../../evil.txt»
  dtd-interno.epub        container.xml with an internal DTD subset
  billion-laughs.epub     the package document is a «billion laughs» entity bomb
  profundo.epub           a chapter 300 elements deep (placeholder) next to a normal one
  pila.epub               a chapter of «<b>» × 200 then 200 000 unmatched «</i>» (quadratic recovery, review R1-1)
  pila-profunda.epub      a chapter of «<b>» × 80 000 then «</i>» × 80 000, next to a normal one
  atributos.epub          a chapter with one element carrying 100 000 attributes, next to a normal one
  capitulos-rotos.epub    every chapter unreadable (bad CRC, deep XML) → «el EPUB está dañado»
  drm.epub                META-INF/rights.xml (DRM)
  cifrado.pdf             an /Encrypt dictionary whose empty user password does not open it
  ciclo.pdf               an outline whose entries point at each other in a cycle
  xmp-gigante.pdf         a 5 MiB (inflated) XMP packet
  no-es-libro.pdf         text that is not a PDF
  notas-largas.lecturas   a sticky note of 71 680 characters (the write path caps 64 KB)
  traversal.lecturas      the book entry is «book/../../evil.pdf»

Usage: scripts/corpus/make-hostile.py [--out conformance/hostile]
"""
import argparse
import hashlib
import json
import os
import struct
import unicodedata
import zipfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DATE = (1980, 1, 1, 0, 0, 0)
CONTAINER = (b'<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             b'<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')


def chapter(body):
    return ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head>'
            '<body>%s</body></html>' % body).encode()


def opf(title, chapters):
    manifest = "".join('<item id="c%d" href="c%d.xhtml" media-type="application/xhtml+xml"/>' % (i, i) for i in range(chapters))
    spine = "".join('<itemref idref="c%d"/>' % i for i in range(chapters))
    return ('<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>%s</dc:title><dc:creator>Corpus Hostil</dc:creator>'
            '<dc:language>es</dc:language></metadata><manifest>%s</manifest><spine>%s</spine></package>'
            % (title, manifest, spine)).encode()


NORMAL = chapter("<h1>Capítulo normal</h1><p>El campo eléctrico de la tormenta crecía sobre la llanura.</p>")


def write_zip(path, entries):
    """entries: (name, bytes, deflate) in order; returns nothing. Deterministic (fixed dates, no extra fields)."""
    with zipfile.ZipFile(path, "w") as z:
        for name, data, deflate in entries:
            info = zipfile.ZipInfo(name, DATE)
            info.compress_type = zipfile.ZIP_DEFLATED if deflate else zipfile.ZIP_STORED
            info.create_system = 3
            info.external_attr = 0o644 << 16
            z.writestr(info, data, compresslevel=9 if deflate else None)


def epub(path, title, chapters, extra=()):
    entries = [("mimetype", b"application/epub+zip", False), ("META-INF/container.xml", CONTAINER, True),
               ("OEBPS/content.opf", opf(title, len(chapters)), True)]
    entries += [("OEBPS/c%d.xhtml" % i, c, True) for i, c in enumerate(chapters)]
    entries += list(extra)
    write_zip(path, entries)


def patch_entry(path, name, crc=None, size=None):
    """Rewrites the CRC-32 and/or the uncompressed size of `name` in its local header and central directory record."""
    data = bytearray(open(path, "rb").read())
    raw = name.encode()
    i = 0
    while True:
        i = data.find(b"PK\x03\x04", i)
        if i < 0:
            break
        n, m = struct.unpack("<HH", data[i + 26:i + 30])
        if bytes(data[i + 30:i + 30 + n]) == raw:
            if crc is not None:
                data[i + 14:i + 18] = struct.pack("<I", crc)
            if size is not None:
                data[i + 22:i + 26] = struct.pack("<I", size)
        i += 4
    i = 0
    while True:
        i = data.find(b"PK\x01\x02", i)
        if i < 0:
            break
        n = struct.unpack("<H", data[i + 28:i + 30])[0]
        if bytes(data[i + 46:i + 46 + n]) == raw:
            if crc is not None:
                data[i + 16:i + 20] = struct.pack("<I", crc)
            if size is not None:
                data[i + 24:i + 28] = struct.pack("<I", size)
        i += 4
    open(path, "wb").write(bytes(data))


class PDF:
    def __init__(self):
        self.objects = []

    def add(self, body):
        self.objects.append(body if isinstance(body, bytes) else body.encode("latin-1"))
        return len(self.objects)

    def stream(self, data, extra=""):
        return self.add(b"<< /Length %d %s >>\nstream\n" % (len(data), extra.encode()) + data + b"\nendstream")

    def write(self, path, root, trailer_extra=""):
        out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for k, body in enumerate(self.objects):
            offsets.append(len(out))
            out += b"%d 0 obj\n" % (k + 1) + body + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(self.objects) + 1)
        for o in offsets:
            out += b"%010d 00000 n \n" % o
        out += b"trailer\n<< /Size %d /Root %d 0 R %s >>\nstartxref\n%d\n%%%%EOF\n" % (
            len(self.objects) + 1, root, trailer_extra.encode(), xref)
        open(path, "wb").write(bytes(out))


def text_page(pdf, pages_id, text, font):
    content = pdf.stream(("BT /F1 12 Tf 72 720 Td (%s) Tj ET" % text).encode("latin-1"))
    return pdf.add("<< /Type /Page /Parent %d 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>"
                   % (pages_id, content, font))


def simple_pdf(path, title, extra_root="", encrypt=False, outline=False, metadata=None):
    pdf = PDF()
    font = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    pages_id = 2
    pdf.add("")  # placeholder for /Pages, filled below
    kids = [text_page(pdf, pages_id, "Pagina %d del libro hostil de prueba" % (i + 1), font) for i in range(3)]
    pdf.objects[pages_id - 1] = ("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % k for k in kids), len(kids))).encode()
    root_extra = extra_root
    if outline:
        # Outlines → A → B → A … (Next pointers form a cycle; Last points back too).
        outlines = len(pdf.objects) + 1
        a, b = outlines + 1, outlines + 2
        pdf.add("<< /Type /Outlines /First %d 0 R /Last %d 0 R /Count 2 >>" % (a, b))
        pdf.add("<< /Title (Uno) /Parent %d 0 R /Next %d 0 R /Prev %d 0 R /First %d 0 R /Last %d 0 R /Dest [%d 0 R /Fit] >>"
                % (outlines, b, b, b, b, kids[0]))
        pdf.add("<< /Title (Dos) /Parent %d 0 R /Next %d 0 R /Prev %d 0 R /First %d 0 R /Last %d 0 R /Dest [%d 0 R /Fit] >>"
                % (outlines, a, a, a, a, kids[1]))
        root_extra += " /Outlines %d 0 R" % outlines
    if metadata is not None:
        packed = zlib.compress(metadata, 9)
        meta = pdf.stream(packed, "/Type /Metadata /Subtype /XML /Filter /FlateDecode")
        root_extra += " /Metadata %d 0 R" % meta
    root = pdf.add("<< /Type /Catalog /Pages %d 0 R%s >>" % (pages_id, root_extra))
    info = pdf.add("<< /Title (%s) /Author (Corpus Hostil) >>" % title)
    trailer = "/Info %d 0 R" % info
    if encrypt:
        enc = pdf.add("<< /Filter /Standard /V 2 /R 3 /Length 128 /P -3904 /O <%s> /U <%s> >>"
                      % ("11" * 32, "22" * 32))
        trailer += " /Encrypt %d 0 R /ID [<%s> <%s>]" % (enc, "33" * 16, "33" * 16)
    pdf.write(path, root, trailer)


def lecturas(path, mutate, book_name=None):
    """A .lecturas built from conformance/archives/basic.lecturas with its manifest changed by `mutate`."""
    src = zipfile.ZipFile(os.path.join(ROOT, "conformance", "archives", "basic.lecturas"))
    manifest = json.loads(src.read("lecturas.json"))
    book_entry = [n for n in src.namelist() if n.startswith("book/")][0]
    book = src.read(book_entry)
    mutate(manifest)
    entries = [("mimetype", src.read("mimetype"), False),
               ("lecturas.json", json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode(), False),
               (book_name or book_entry, book, False)]
    write_zip(path, entries)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(ROOT, "conformance", "hostile"))
    a = ap.parse_args()
    out = a.out
    os.makedirs(out, exist_ok=True)
    p = lambda n: os.path.join(out, n)

    # Lying sizes: 900 KB of text declared as 1 000 bytes.
    big = chapter("<p>" + "palabra " * 112_000 + "</p>")
    epub(p("bomba-mentirosa.epub"), "Bomba mentirosa", [big])
    patch_entry(p("bomba-mentirosa.epub"), "OEBPS/c0.xhtml", size=1000)
    # Ratio: the package document is 3 MB of zeros.
    write_zip(p("bomba-ratio.epub"), [("mimetype", b"application/epub+zip", False), ("META-INF/container.xml", CONTAINER, True),
                                       ("OEBPS/content.opf", b"\0" * (3 << 20), True)])
    # Wrong CRC on the only chapter.
    epub(p("crc.epub"), "CRC", [NORMAL])
    patch_entry(p("crc.epub"), "OEBPS/c0.xhtml", crc=0xDEADBEEF)
    # Duplicate names.
    nfc = unicodedata.normalize("NFC", "OEBPS/canción.xhtml")
    nfd = unicodedata.normalize("NFD", "OEBPS/canción.xhtml")
    epub(p("duplicados-nfc.epub"), "Duplicados", [NORMAL], extra=[(nfc, NORMAL, True), (nfd, NORMAL, True)])
    epub(p("duplicados-mayusculas.epub"), "Mayúsculas", [NORMAL], extra=[("OEBPS/extra.xhtml", NORMAL, True), ("OEBPS/EXTRA.XHTML", NORMAL, True)])
    epub(p("traversal.epub"), "Traversal", [NORMAL], extra=[("../../evil.txt", b"x", True)])
    # DTDs.
    write_zip(p("dtd-interno.epub"), [("mimetype", b"application/epub+zip", False),
                                       ("META-INF/container.xml", b'<?xml version="1.0"?><!DOCTYPE c [<!ENTITY x "xxxxxxxx">]><container/>', True)])
    laughs = '<!ENTITY a0 "jajaja">' + "".join('<!ENTITY a%d "%s">' % (i, ("&a%d;" % (i - 1)) * 10) for i in range(1, 10))
    write_zip(p("billion-laughs.epub"), [("mimetype", b"application/epub+zip", False), ("META-INF/container.xml", CONTAINER, True),
                                          ("OEBPS/content.opf", ('<?xml version="1.0"?><!DOCTYPE package [%s]><package>&a9;</package>' % laughs).encode(), True)])
    # Deep and recovery bombs (each next to a normal chapter, so the book is added with its text).
    epub(p("profundo.epub"), "Profundo", [NORMAL, chapter("<div>" * 300 + "hondo" + "</div>" * 300)])
    epub(p("pila.epub"), "Pila", [NORMAL, ("<p>x" + "<b>" * 200 + "</i>" * 200_000).encode()])
    epub(p("pila-profunda.epub"), "Pila profunda", [NORMAL, ("<p>x" + "<b>" * 80_000 + "</i>" * 80_000).encode()])
    epub(p("atributos.epub"), "Atributos", [NORMAL, ("<p " + " ".join('a%d=""' % i for i in range(100_000)) + ">x").encode()])
    # Every chapter damaged.
    epub(p("capitulos-rotos.epub"), "Capítulos rotos", [NORMAL, chapter("<div>" * 300 + "x" + "</div>" * 300)])
    patch_entry(p("capitulos-rotos.epub"), "OEBPS/c0.xhtml", crc=0x12345678)
    epub(p("drm.epub"), "Protegido", [NORMAL], extra=[("META-INF/rights.xml", b"<rights/>", True)])
    # PDFs.
    simple_pdf(p("cifrado.pdf"), "Cifrado", encrypt=True)
    simple_pdf(p("ciclo.pdf"), "Ciclo", outline=True)
    xmp = (b'<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF '
           b'xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/">'
           b'<dc:title><rdf:Alt><rdf:li xml:lang="x-default">Titulo XMP enorme</rdf:li></rdf:Alt></dc:title>'
           + b" " * (5 << 20) + b"</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>")
    simple_pdf(p("xmp-gigante.pdf"), "Titulo Info", metadata=xmp)
    open(p("no-es-libro.pdf"), "wb").write(b"hola, esto no es un PDF\n" * 10)
    # .lecturas.

    def long_sticky(m):
        m["stickyNotes"] = [{"anchor": {"kind": "pdf", "page": 1, "x": 100, "y": 100}, "color": "yellow", "createdAt": 1700000000300,
                             "id": "stbasicstbasic22", "position": 1.1, "strokes": [], "text": "a" * 71_680, "updatedAt": 1700000000300}]
    lecturas(p("notas-largas.lecturas"), long_sticky)
    lecturas(p("traversal.lecturas"), lambda m: None, book_name="book/../../evil.pdf")
    for name in sorted(os.listdir(out)):
        if name != "expected.json":
            print("%-28s %8d bytes  %s" % (name, os.path.getsize(p(name)), hashlib.sha256(open(p(name), "rb").read()).hexdigest()[:12]))


if __name__ == "__main__":
    main()
