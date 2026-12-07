#!/usr/bin/env python3
"""Generates the `round7` HTTP fixtures (review round 7 of link previews, used by s19_review_round7 and the CLI tests).

Usage: python3 -I conformance/http/round7/generate.py   (rewrites this directory; deterministic, < 1 s)

- bomba.png: a 17 KB one-bit PNG declaring 12000 x 12000 pixels (144 M, past the 64 M a preview image may declare and
  the 134 M an image card may): never decoded. articulo-bomba (its og:image) keeps its title and gets its icon instead;
  a link straight to it is a file card without image; `add image` refuses it.
- adobe.pdf: a Type 1 font whose ToUnicode declares `<0000> <FFFF>` as codespace but maps one-byte codes (what Adobe
  PDF Library writes): simple fonts always use one-byte codes, so the first line "CLIMATE CHANGE 2023" is read.
- cmap-rangos.pdf: a ToUnicode CMap with a 4-byte codespace whose 2000 bfrange lines of 65536 codes each would create
  131 M entries: parsing stops at the per-CMap budget; the bfchar entries before them still decode "Hola mundo", and the
  page is not rendered (a CMap cut at its budget is hostile: some renderers, PDFBox for one, expand it whole).
- trazos.pdf: 20000 full-page strokes (60000 operators, past the 50000 a render may draw): first line read, no render.
- formulario-trazos.pdf: a Form XObject of 6000 strokes drawn 10 times (180000 operators): no render.
- dibujo.pdf: 300 strokes: rendered.
- YouTube video aaaaaaaaaaa: oEmbed 400, thumbnails 404, a watch page without Open Graph: title "Video de YouTube · <id>".
- tienda.test/dp/B0D1XD1ZV3: og:description = og:title: no summary.
- evil.test resolves to a public AND a loopback address: its og:image on 127.0.0.1 is never requested.
- pagina-a / pagina-b: two articles with their own title and image (a card re-pointed from one to the other);
  foto-redirigida.png redirects to 127.0.0.1 (refused for `add image`).

Hosts: r7.test, evil.test, tienda.test (reserved test names) and www.youtube.com / i.ytimg.com replies made up here:
nothing here can reach a real server.
"""
import json
import struct
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
BASE = "https://r7.test"


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def png(width, height, rgb=None, bits=8):
    """A PNG: one-bit gray all black when rgb is None (rows of zeros), else an RGB image of one colour."""
    if rgb is None:
        ihdr = struct.pack(">IIBBBBB", width, height, 1, 0, 0, 0, 0)
        row = b"\x00" + b"\x00" * ((width + 7) // 8)
    else:
        ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        row = b"\x00" + bytes(rgb) * width
    c = zlib.compressobj(9)
    data = b"".join(c.compress(row) for _ in range(height)) + c.flush()
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", data) + chunk(b"IEND", b"")


def stream(dict_body, data, flate=False):
    if flate:
        data = zlib.compress(data, 9)
        dict_body = dict_body + b" /Filter /FlateDecode"
    return b"<< " + dict_body + b" /Length " + str(len(data)).encode() + b" >>\nstream\n" + data + b"\nendstream"


def write_pdf(objects):
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return bytes(out)


CATALOG = b"<< /Type /Catalog /Pages 2 0 R >>"
PAGES = b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
HELVETICA = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
STROKE = b"0 0 m 612 792 l S\n"


def page(resources):
    return b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << " + resources + b" >> /Contents 4 0 R >>"


def text(s, font=b"F1"):
    return b"BT /" + font + b" 24 Tf 72 700 Td (" + s + b") Tj ET\n"


def cmap(codespace, body):
    return (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Lienzo def\n"
            b"1 begincodespacerange " + codespace + b" endcodespacerange\n" + body
            + b"\nendcmap CMapName currentdict /CMap defineresource pop end end\n")


def adobe():
    # Adobe PDF Library: a one-byte Type 1 font with a two-byte codespace and one-byte mappings.
    tu = cmap(b"<0000> <FFFF>", b"1 beginbfrange <20> <7E> <0020> endbfrange")
    content = b"BT /T1_0 1 Tf 24 0 0 24 72 700 Tm [(CLIMATE CHANGE)-250 (2023)]TJ ET\n"
    font = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding /ToUnicode 6 0 R >>"
    return write_pdf([CATALOG, PAGES, page(b"/Font << /T1_0 5 0 R >>"), stream(b"", content), font,
                      stream(b"", tu, flate=True)])


def cmap_rangos():
    chars = b"".join(b"<%02X> <%04X>\n" % (ord(c), ord(c)) for c in "Hola mund")
    ranges = b"".join(b"<%08X> <%08X> <0041>\n" % (i << 16, (i << 16) | 0xFFFF) for i in range(1, 2001))
    tu = cmap(b"<00000000> <FFFFFFFF>", b"9 beginbfchar\n" + chars + b"endbfchar\n2000 beginbfrange\n" + ranges + b"endbfrange")
    font = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding /ToUnicode 6 0 R >>"
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"", text(b"Hola mundo"), flate=True), font,
                      stream(b"", tu, flate=True)])


def strokes(n, line):
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >>"), stream(b"", text(line) + STROKE * n, flate=True), HELVETICA])


def formulario_trazos():
    content = text(b"Formulario de trazos") + b"q /Fm1 Do Q\n" * 10
    form = stream(b"/Type /XObject /Subtype /Form /BBox [0 0 612 792]", STROKE * 6000, flate=True)
    return write_pdf([CATALOG, PAGES, page(b"/Font << /F1 5 0 R >> /XObject << /Fm1 6 0 R >>"), stream(b"", content, flate=True),
                      HELVETICA, form])


def html(title, image=None, description=None, icon=None, site=None):
    head = [b"<!DOCTYPE html>", b"<html lang=\"es\"><head><meta charset=\"utf-8\">",
            b"<meta property=\"og:title\" content=\"" + title.encode() + b"\">"]
    if description:
        head.append(b"<meta property=\"og:description\" content=\"" + description.encode() + b"\">")
    if image:
        head.append(b"<meta property=\"og:image\" content=\"" + image.encode() + b"\">")
    if site:
        head.append(b"<meta property=\"og:site_name\" content=\"" + site.encode() + b"\">")
    if icon:
        head.append(b"<link rel=\"icon\" href=\"" + icon.encode() + b"\">")
    head.append(b"<title>" + title.encode() + b"</title></head><body><h1>" + title.encode() + b"</h1></body></html>\n")
    return b"\n".join(head)


AMAZON_TITLE = ("Amazon.com: Auriculares inalámbricos con cancelación de ruido, 60 horas de batería, Bluetooth 5.3, "
                "estuche de carga, color negro : Electrónica")
YT = "aaaaaaaaaaa"

FILES = {
    "bomba.png": lambda: png(12000, 12000),
    "a.png": lambda: png(40, 30, (200, 40, 40)),
    "b.png": lambda: png(30, 40, (40, 40, 200)),
    "icono.png": lambda: png(32, 32, (40, 160, 40)),
    "articulo-bomba.html": lambda: html("Artículo con una imagen bomba", image="/bomba.png", icon="/icono.png",
                                        description="La imagen declara 144 millones de píxeles."),
    "pagina-a.html": lambda: html("Página A", image="/a.png", description="Primera página.", site="Ronda 7"),
    "pagina-b.html": lambda: html("Página B", image="/b.png", description="Segunda página.", site="Ronda 7"),
    "adobe.pdf": adobe,
    "cmap-rangos.pdf": cmap_rangos,
    "trazos.pdf": lambda: strokes(20000, b"Hola trazos"),
    "formulario-trazos.pdf": formulario_trazos,
    "dibujo.pdf": lambda: strokes(300, b"Un dibujo"),
    "watch.html": lambda: b"<!DOCTYPE html>\n<html><head><title>- YouTube</title></head><body></body></html>\n",
    "400.txt": lambda: b"Bad Request\n",
    "404.html": lambda: b"<!DOCTYPE html>\n<title>404</title>\n",
    "tienda.html": lambda: html(AMAZON_TITLE, description=AMAZON_TITLE, icon="/icono.png"),
    "evil.html": lambda: html("Una página con trampa", image="http://127.0.0.1:8080/router/backup.png",
                              icon="http://127.0.0.1:8080/favicon.ico"),
}


def ex(url, body, ctype, status=200, headers=None):
    h = {"content-type": ctype}
    h.update(headers or {})
    return {"url": url, "status": status, "headers": h, "body": body}


def main():
    for name, make in FILES.items():
        (HERE / name).write_bytes(make())
    exchanges = [
        ex(f"{BASE}/articulo-bomba", "articulo-bomba.html", "text/html; charset=utf-8"),
        ex(f"{BASE}/bomba.png", "bomba.png", "image/png"),
        ex(f"{BASE}/icono.png", "icono.png", "image/png"),
        ex(f"{BASE}/pagina-a", "pagina-a.html", "text/html; charset=utf-8"),
        ex(f"{BASE}/pagina-b", "pagina-b.html", "text/html; charset=utf-8"),
        ex(f"{BASE}/a.png", "a.png", "image/png"),
        ex(f"{BASE}/b.png", "b.png", "image/png"),
        {"url": f"{BASE}/foto-redirigida.png", "status": 302, "headers": {"location": "http://127.0.0.1:8080/router/backup.png"}},
        ex(f"{BASE}/adobe.pdf", "adobe.pdf", "application/pdf"),
        ex(f"{BASE}/cmap-rangos.pdf", "cmap-rangos.pdf", "application/pdf"),
        ex(f"{BASE}/trazos.pdf", "trazos.pdf", "application/pdf"),
        ex(f"{BASE}/formulario-trazos.pdf", "formulario-trazos.pdf", "application/pdf"),
        ex(f"{BASE}/dibujo.pdf", "dibujo.pdf", "application/pdf"),
        ex(f"{BASE}/favicon.ico", "404.html", "text/html", status=404),
        ex("https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D" + YT, "400.txt",
           "text/html", status=400),
        ex(f"https://i.ytimg.com/vi/{YT}/maxresdefault.jpg", "404.html", "text/html", status=404),
        ex(f"https://i.ytimg.com/vi/{YT}/hqdefault.jpg", "404.html", "text/html", status=404),
        ex(f"https://www.youtube.com/watch?v={YT}", "watch.html", "text/html; charset=utf-8"),
        ex("https://tienda.test/dp/B0D1XD1ZV3", "tienda.html", "text/html; charset=utf-8"),
        ex("https://tienda.test/icono.png", "icono.png", "image/png"),
        ex("https://evil.test/articulo", "evil.html", "text/html; charset=utf-8"),
        ex("https://evil.test/favicon.ico", "404.html", "text/html", status=404),
        # Present so that a request to them would succeed (and show up): the guard must never ask.
        ex("http://127.0.0.1:8080/router/backup.png", "a.png", "image/png"),
        ex("http://127.0.0.1:8080/favicon.ico", "icono.png", "image/png"),
    ]
    doc = {
        "description": "Review round 7: image bombs, Adobe one-byte CMaps, CMap entry and render-operator budgets, a removed "
                       "YouTube video, a summary equal to the title, a mixed public/private DNS answer (generate.py)",
        "hosts": {"evil.test": ["93.184.216.34", "127.0.0.1"]},
        "exchanges": exchanges,
    }
    (HERE / "exchanges.json").write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
