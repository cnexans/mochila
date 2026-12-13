#!/usr/bin/env python3
"""Deterministic synthetic test corpus for Lecturas (stdlib only; docs/SPEC.md «Tests and Make targets» `corpus`).

    scripts/corpus/make-corpus.py --out DIR [--pdfs N] [--epubs N] [--big] [--hostile]

Writes PDFs (text pages with Info metadata, an ISBN on page 2 of some, a full-bleed image cover, a «scanned» book,
optionally a 1000-page PDF), EPUBs (EPUB 3 with nav and cover-image, EPUB 2 with NCX, a DRM-protected one) and, with
--hostile, hostile inputs (zip bomb, path traversal, internal DTD, not a book). Same arguments → same bytes. Never
uses real user files.
"""
import argparse
import os
import random
import struct
import zipfile
import zlib

WORDS = ("la de que el en y a los se del las un por con no una su para es al lo como más o pero sus le ha me si sin "
         "sobre este ya entre cuando todo esta ser son dos también fue había era muy años hasta desde está mi porque "
         "qué sólo han yo hay vez puede todos así nos ni parte tiene él uno donde bien tiempo mismo ese ahora cada e "
         "vida otro después te otros aunque esa eso hace otra gobierno tan durante siempre día tanto ella tres sí "
         "dijo sido gran país según menos mundo año antes estado contra sino forma caso nada hacer general estaba "
         "poco estos presidente mayor ante unos les algo hacia casa ellos ayer hecho primera mucho mientras además "
         "quien momento millones esto españa hombre está pues hoy lugar madrid nacional trabajo otras mejor nuevo "
         "decir algunos entonces todas días debe política cómo casi toda tal luego pasado primer medio va estas sea "
         "tenía nunca poder aquí ver veces embargo partido personas grupo cuenta pueden tienen misma nueva cual fueron "
         "mujer frente josé tras cosas fin ciudad he social manera tener sistema será historia muchos juan tipo cuatro "
         "dentro nuestro punto dice ello cualquier noche aún agua parece haber situación fuera bajo grandes nuestra "
         "ejemplo acuerdo habían usted estados hizo nadie países horas posible tarde ley importante guerra desarrollo "
         "proceso realidad sentido lado mí tu cambio allí mano eran estar san número sociedad unas centro padre gente "
         "final relación cuerpo obra incluso través último madre mis modo problema cinco carlos hombres información "
         "ojos muerte nombre algunas público mujeres siglo todavía meses mañana esos nosotros hora muchas pueblo "
         "alguna dar problemas don da tú derecho verdad maría unidos podría sería junto cabeza aquel luis cuanto "
         "tierra equipo segundo director dicho cierto casos manos nivel podía familia largo partir falta llegar propio "
         "ministro cosa primero seguridad hemos mal trata algún tuvo respecto semana varios real sé voz paso señor mil "
         "quiere mundial niño año español ñandú pequeño otoño sueño compañía montaña").split()

SURNAMES = ["García", "Fernández", "López", "Martínez", "Sánchez", "Pérez", "Gómez", "Martín", "Jiménez", "Ruiz",
            "Hernández", "Díaz", "Moreno", "Álvarez", "Muñoz", "Romero", "Alonso", "Gutiérrez", "Navarro", "Torres"]
NAMES = ["Ana", "Luis", "María", "Jorge", "Lucía", "Pablo", "Elena", "Tomás", "Sofía", "Andrés", "Clara", "Iñaki"]


def isbn13(rng):
    body = "978" + "".join(str(rng.randrange(10)) for _ in range(9))
    s = sum(int(c) * (1 if i % 2 == 0 else 3) for i, c in enumerate(body))
    return body + str((10 - s % 10) % 10)


def pdf_string(s):
    """A PDF text string: PDFDocEncoding-safe ASCII literal, else UTF-16BE hex with BOM."""
    try:
        s.encode("ascii")
        return "(" + s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)") + ")"
    except UnicodeEncodeError:
        return "<FEFF" + s.encode("utf-16-be").hex().upper() + ">"


def win_ansi(s):
    return s.encode("cp1252", errors="replace")


class PDF:
    def __init__(self):
        self.objects = []

    def add(self, body):
        self.objects.append(body if isinstance(body, bytes) else body.encode("latin-1"))
        return len(self.objects)

    def stream(self, data, extra=""):
        comp = zlib.compress(data, 9)
        return self.add(b"<< /Length %d /Filter /FlateDecode %s >>\nstream\n" % (len(comp), extra.encode()) + comp + b"\nendstream")

    def write(self, path, root, info):
        out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for i, body in enumerate(self.objects, 1):
            offsets.append(len(out))
            out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(self.objects) + 1)
        for o in offsets:
            out += b"%010d 00000 n \n" % o
        out += b"trailer\n<< /Size %d /Root %d 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(self.objects) + 1, root, info, xref)
        with open(path, "wb") as f:
            f.write(out)


def make_pdf(path, title, author, pages, rng, isbn=None, cover_image=False, scanned=False, creator="Corpus"):
    pdf = PDF()
    font = pdf.add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    image = None
    if cover_image or scanned:
        w, h = 60, 90
        raw = bytearray()
        for y in range(h):
            for x in range(w):
                raw += bytes(((x * 4 + y) % 256, (y * 3) % 256, 120))
        image = pdf.stream(bytes(raw), "/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8" % (w, h))
    page_ids = []
    pages_id = len(pdf.objects) + 2 * pages + 1
    for p in range(pages):
        ops = []
        if (cover_image and p == 0) or scanned:
            ops.append("q 595 0 0 842 0 0 cm /Im1 Do Q")
        if cover_image and p == 0:
            ops.append("BT /F1 28 Tf 60 700 Td " + "(" + win_ansi(title)[:40].decode("cp1252").replace("(", "").replace(")", "") + ") Tj ET")
        elif not scanned or p % 10 == 0:
            y = 780
            lines = 3 if scanned else 34
            for i in range(lines):
                words = " ".join(rng.choice(WORDS) for _ in range(11))
                if p == 1 and i == 2 and isbn:
                    words = "ISBN: " + isbn[:3] + "-" + isbn[3:5] + "-" + isbn[5:9] + "-" + isbn[9:12] + "-" + isbn[12:]
                if i == 0:
                    words = "Capitulo %d. %s" % (p + 1, words)
                text = win_ansi(words).replace(b"\\", b"").replace(b"(", b"").replace(b")", b"")
                ops.append("BT /F1 11 Tf 50 %d Td (" % y + text.decode("latin-1") + ") Tj ET")
                y -= 21
        content = pdf.stream("\n".join(ops).encode("latin-1"))
        res = "/Font << /F1 %d 0 R >>" % font + (" /XObject << /Im1 %d 0 R >>" % image if image else "")
        page_ids.append(pdf.add("<< /Type /Page /Parent %d 0 R /MediaBox [0 0 595 842] /Resources << %s >> /Contents %d 0 R >>" % (pages_id, res, content)))
    real_pages_id = pdf.add("<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % i for i in page_ids), len(page_ids)))
    # Fix the forward reference if object numbering differs.
    if real_pages_id != pages_id:
        for i in page_ids:
            pdf.objects[i - 1] = pdf.objects[i - 1].replace(b"/Parent %d 0 R" % pages_id, b"/Parent %d 0 R" % real_pages_id)
    root = pdf.add("<< /Type /Catalog /Pages %d 0 R /Lang (es) >>" % real_pages_id)
    info_items = "/Creator %s /Producer (Lecturas corpus)" % pdf_string(creator)
    if title:
        info_items += " /Title " + pdf_string(title)
    if author:
        info_items += " /Author " + pdf_string(author)
    info = pdf.add("<< %s >>" % info_items)
    pdf.write(path, root, info)


def zip_write(path, entries, compress=True):
    with zipfile.ZipFile(path, "w") as z:
        for name, data in entries:
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED if name == "mimetype" or not compress else zipfile.ZIP_DEFLATED
            z.writestr(info, data)


def png(w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def make_epub(path, title, author, chapters, rng, version=3, cover=True, drm=False, isbn=None, sections=0):
    """`sections` > 0: each chapter has that many `<h2 id="sK">` sections of 10 long paragraphs, and the TOC links
    every section by fragment (the shape of O'Reilly EPUBs: a few long items, many fragment targets)."""
    container = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    manifest, spine, files = [], [], []
    for c in range(chapters):
        if sections:
            paras = "".join('<h2 id="s%d">Sección %d.%d</h2>%s' % (k + 1, c + 1, k + 1, "".join(
                "<p>%s</p>" % " ".join(rng.choice(WORDS) for _ in range(120)) for _ in range(10))) for k in range(sections))
        else:
            paras = "".join("<p>%s</p>" % " ".join(rng.choice(WORDS) for _ in range(40)) for _ in range(12))
        doc = ('<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Cap</title></head>'
               '<body><h1>Capítulo %d</h1>%s</body></html>' % (c + 1, paras))
        files.append(("OEBPS/ch%02d.xhtml" % (c + 1), doc.encode()))
        manifest.append('<item id="ch%d" href="ch%02d.xhtml" media-type="application/xhtml+xml"/>' % (c + 1, c + 1))
        spine.append('<itemref idref="ch%d"/>' % (c + 1))
    if cover:
        files.append(("OEBPS/cover.png", png(60, 90, (40, 90, 160))))
        manifest.append('<item id="cover" href="cover.png" media-type="image/png"%s/>' % (' properties="cover-image"' if version == 3 else ""))
    if version == 3:
        nav = ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
               '<body><nav epub:type="toc"><ol>%s</ol></nav></body></html>' % "".join(
                   '<li><a href="ch%02d.xhtml">Capítulo %d</a>%s</li>' % (c + 1, c + 1, "<ol>%s</ol>" % "".join(
                       '<li><a href="ch%02d.xhtml#s%d">Sección %d.%d</a></li>' % (c + 1, k + 1, c + 1, k + 1) for k in range(sections))
                       if sections else "") for c in range(chapters)))
        files.append(("OEBPS/nav.xhtml", nav.encode()))
        manifest.append('<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>')
    else:
        ncx = ('<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>%s</navMap></ncx>' % "".join(
            '<navPoint id="n%d"><navLabel><text>Capítulo %d</text></navLabel><content src="ch%02d.xhtml"/>%s</navPoint>' % (c, c + 1, c + 1, "".join(
                '<navPoint id="n%d-%d"><navLabel><text>Sección %d.%d</text></navLabel><content src="ch%02d.xhtml#s%d"/></navPoint>'
                % (c, k, c + 1, k + 1, c + 1, k + 1) for k in range(sections))) for c in range(chapters)))
        files.append(("OEBPS/toc.ncx", ncx.encode()))
        manifest.append('<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>')
    meta = '<dc:title>%s</dc:title><dc:creator>%s</dc:creator><dc:language>es</dc:language><dc:date>1899-05-01</dc:date>' % (title, author)
    if isbn:
        meta += '<dc:identifier>urn:isbn:%s</dc:identifier>' % isbn
    if cover and version == 2:
        meta += '<meta name="cover" content="cover"/>'
    opf = ('<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="%s.0" unique-identifier="id">'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">%s</metadata><manifest>%s</manifest><spine%s>%s</spine></package>'
           % (version, meta, "".join(manifest), ' toc="ncx"' if version == 2 else "", "".join(spine)))
    entries = [("mimetype", b"application/epub+zip"), ("META-INF/container.xml", container.encode()), ("OEBPS/content.opf", opf.encode())] + files
    if drm:
        entries.append(("META-INF/rights.xml", b"<rights/>"))
    zip_write(path, entries)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--pdfs", type=int, default=50)
    ap.add_argument("--epubs", type=int, default=10)
    ap.add_argument("--big", action="store_true", help="also the 1000-page PDF")
    ap.add_argument("--hostile", action="store_true")
    ap.add_argument("--long-epub", action="store_true",
                    help="also manual-largo.epub: 24 long chapters, 8 fragment-linked sections each (a seed-wst shape)")
    ap.add_argument("--seed", type=int, default=7)
    a = ap.parse_args()
    rng = random.Random(a.seed)
    os.makedirs(os.path.join(a.out, "pdf"), exist_ok=True)
    os.makedirs(os.path.join(a.out, "epub"), exist_ok=True)
    for i in range(a.pdfs):
        n_auth = 1 + (i % 4 == 3) + (i % 7 == 6) * 3
        author = ", ".join("%s %s" % (rng.choice(NAMES), rng.choice(SURNAMES)) for _ in range(n_auth))
        title = "%s %s" % (rng.choice(["Historia de", "Tratado de", "Apuntes de", "Manual de", "Ensayo sobre"]),
                           " ".join(rng.choice(WORDS) for _ in range(1 + i % 4)))
        pages = [20, 60, 120, 250, 400][i % 5] if i % 5 != 4 else 320
        pages = min(pages, 60 + i * 3) if i > 4 else pages
        kind = "cover" if i == 1 else "scanned" if i == 2 else "plain"
        make_pdf(os.path.join(a.out, "pdf", "libro-%02d.pdf" % (i + 1)), title if i % 6 else "", author if i % 6 else "Administrator",
                 pages, rng, isbn=isbn13(rng) if i % 3 == 0 else None, cover_image=kind == "cover", scanned=kind == "scanned")
    if a.big:
        make_pdf(os.path.join(a.out, "pdf", "grande-1000.pdf"), "El libro de mil páginas", "Ana Martínez", 1000, rng)
    for i in range(a.epubs):
        make_epub(os.path.join(a.out, "epub", "libro-%02d.epub" % (i + 1)), "Novela %d %s" % (i + 1, rng.choice(WORDS)),
                  "%s %s" % (rng.choice(NAMES), rng.choice(SURNAMES)), 3 + i % 6, rng, version=3 if i % 2 == 0 else 2,
                  cover=i % 3 != 2, isbn=isbn13(rng) if i % 4 == 0 else None)
    if a.long_epub:
        make_epub(os.path.join(a.out, "epub", "manual-largo.epub"), "Manual largo de arquitectura", "Neal Ford", 24, rng,
                  version=2, cover=False, sections=8)
    if a.hostile:
        h = os.path.join(a.out, "hostile")
        os.makedirs(h, exist_ok=True)
        make_epub(os.path.join(h, "drm.epub"), "Protegido", "Nadie", 2, rng, drm=True)
        with open(os.path.join(h, "no-es-libro.pdf"), "wb") as f:
            f.write(b"hola, esto no es un PDF\n" * 10)
        # Zip bomb: a 200 MB entry of zeros compressed ~1000:1 inside an EPUB.
        bomb = zlib.compressobj(9, zlib.DEFLATED, -15)
        data = bomb.compress(b"\0" * (200 << 20)) + bomb.flush()
        with zipfile.ZipFile(os.path.join(h, "bomba.epub"), "w") as z:
            z.writestr(zipfile.ZipInfo("mimetype", (1980, 1, 1, 0, 0, 0)), b"application/epub+zip")
            z.writestr(zipfile.ZipInfo("META-INF/container.xml", (1980, 1, 1, 0, 0, 0)),
                       b'<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="a.opf"/></rootfiles></container>')
            zi = zipfile.ZipInfo("a.opf", (1980, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(zi, b"\0" * (200 << 20))
        zip_write(os.path.join(h, "traversal.epub"), [("mimetype", b"application/epub+zip"), ("../../evil.txt", b"x")])
        zip_write(os.path.join(h, "dtd.epub"), [("mimetype", b"application/epub+zip"),
                                                  ("META-INF/container.xml", b'<?xml version="1.0"?><!DOCTYPE c [<!ENTITY x "xxxxxxxx">]><container/>')])


if __name__ == "__main__":
    main()
