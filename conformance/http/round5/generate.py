#!/usr/bin/env python3
"""Generates the `round5` and `round5-later` HTTP fixtures (review round 5 of link previews).

Usage: python3 -I conformance/http/round5/generate.py   (rewrites both directories; deterministic)

- round5/: image candidate fallback (404 → SVG → image_src) and the 3-candidate limit; the SSRF guard (a public page
  whose og:image / twitter:image / image_src / icons / redirect / meta refresh point at loopback, LAN, link-local or
  cloud-metadata addresses, plus a LAN page the user asked for); an unreachable host (no browser retry, no favicon);
  PDFs with junk Info titles (QuarkXPress file name, "Microsoft Word - …") and a ToUnicode bfrange at <FFFFFFFF>;
  a direct image with a de-slugged file title; YouTube watch-page fallbacks (oEmbed 401 / oEmbed without title /
  a consent redirect); pages for the refresh cases.
- round5-later/: the same refresh pages later: /articulo still declares its og:image but the download times out
  (the card keeps its image), /cambia no longer has an image (cleared, icon instead).

Hosts are reserved test names (r5.test, cdn.r5.test, caido.r5.test) or private addresses that the previewer must
never request from a public page: nothing here can reach a real server.
"""
import json
import struct
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
LATER = HERE.parent / "round5-later"
BASE = "https://r5.test"


def png(width, height, rgb=(40, 90, 200)):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def ico(png_bytes, size):
    return struct.pack("<HHH", 0, 1, 1) + struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png_bytes), 22) + png_bytes


def pdf(content: bytes, font: bytes, extra=(), info: bytes = None) -> bytes:
    """One Letter page; `font` is the /F1 font dictionary; `extra` are more objects (numbered from 6)."""
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        b"<< /Length " + str(len(content)).encode() + b" >>\nstream\n" + content + b"\nendstream",
        font,
    ] + list(extra)
    if info:
        objects.append(info)
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    trailer = f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R"
    if info:
        trailer += f" /Info {len(objects)} 0 R"
    out += (trailer + f" >>\nstartxref\n{xref}\n%%EOF\n").encode()
    return bytes(out)


HELVETICA = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"


def text_pdf(lines, title=None):
    ops = ["BT", "/F1 20 Tf", "72 720 Td"]
    for i, line in enumerate(lines):
        if i:
            ops.append("0 -28 Td")
        ops.append(f"({line}) Tj")
    ops.append("ET")
    info = (b"<< /Title (" + title.encode("latin-1") + b") /Producer (Lienzo conformance) >>") if title else None
    return pdf("\n".join(ops).encode("latin-1"), HELVETICA, info=info)


def cmap_pdf():
    # ToUnicode: one-byte codes; a bfrange array starting at <FFFFFFFF> (must not overflow nor wrap to code 0),
    # then plain bfchar entries. The page shows codes 00 41 42: only "AB" decodes.
    cmap = (b"/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n"
            b"1 begincodespacerange\n<00> <FF>\nendcodespacerange\n"
            b"1 beginbfrange\n<FFFFFFFF> <FFFFFFFF> [<0058> <0059> <005A>]\nendbfrange\n"
            b"2 beginbfchar\n<41> <0041>\n<42> <0042>\nendbfchar\n"
            b"endcmap\nend\nend")
    font = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /ToUnicode 6 0 R >>"
    stream = b"<< /Length " + str(len(cmap)).encode() + b" >>\nstream\n" + cmap + b"\nendstream"
    return pdf(b"BT /F1 24 Tf 72 700 Td <004142> Tj ET", font, extra=[stream])


def html(head, body=""):
    return f"<!DOCTYPE html>\n<html>\n<head>\n{head}\n</head>\n<body>\n{body}\n</body>\n</html>\n".encode("utf-8")


class Fixture:
    def __init__(self, directory: Path, description: str):
        self.directory = directory
        self.description = description
        self.exchanges = []
        self.files = {}

    def add(self, url, status=200, ctype=None, body=None, name=None, ua=None, location=None, error=None, kind=None):
        e = {"url": BASE + url if url.startswith("/") else url}
        if ua:
            e["ua"] = ua
        if error:
            e["error"] = error
            if kind:
                e["errorKind"] = kind
            self.exchanges.append(e)
            return
        e["status"] = status
        headers = {}
        if ctype:
            headers["content-type"] = ctype
        if location:
            headers["location"] = location
        if headers:
            e["headers"] = headers
        if body is not None:
            self.files[name] = body
            e["body"] = name
        self.exchanges.append(e)

    def write(self):
        self.directory.mkdir(exist_ok=True)
        for old in self.directory.iterdir():
            if old.name != "generate.py":
                old.unlink()
        for name, data in self.files.items():
            (self.directory / name).write_bytes(data)
        doc = {"description": self.description, "exchanges": self.exchanges}
        (self.directory / "exchanges.json").write_text(json.dumps(doc, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
        print(f"{self.directory.name}: {len(self.exchanges)} exchanges, {len(self.files)} files")


photo = png(300, 200, (30, 160, 90))
icon = png(32, 32, (220, 60, 40))
favicon = ico(png(16, 16, (10, 120, 60)), 16)
not_found = b"<h1>404</h1>"

f = Fixture(HERE, "Review round 5 (generated by generate.py): image candidates, SSRF guard, unreachable host, junk PDF "
                  "titles, ToUnicode overflow, file titles, YouTube watch-page fallbacks, refresh pages.")

# A. og:image 404 → twitter:image SVG (unusable) → image_src works.
f.add("/candidatos", ctype="text/html", name="candidatos.html", body=html(
    '<meta property="og:title" content="Candidatos de imagen">\n'
    '<meta property="og:image" content="/no-existe.png">\n'
    '<meta name="twitter:image" content="/dibujo.svg">\n'
    '<link rel="image_src" href="//cdn.r5.test/foto.png">'))
f.add("/no-existe.png", status=404, ctype="text/html", body=not_found, name="404.html")
f.add("/dibujo.svg", ctype="image/svg+xml", body=b'<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>',
      name="dibujo.svg")
f.add("https://cdn.r5.test/foto.png", ctype="image/png", body=photo, name="foto.png")

# B. Only 3 candidates are tried: the 4th (which works) is not; the icon chain follows.
f.add("/cuatro", ctype="text/html", name="cuatro.html", body=html(
    '<meta property="og:title" content="Cuatro candidatos">\n'
    '<meta property="og:image" content="/x1.png">\n'
    '<meta property="og:image:secure_url" content="/x2.png">\n'
    '<meta name="twitter:image" content="/x3.png">\n'
    '<link rel="image_src" href="/bueno.png">\n'
    '<link rel="icon" href="/icono.png" sizes="32x32">'))
for name in ("x1", "x2", "x3"):
    f.add(f"/{name}.png", status=404, ctype="text/html", body=not_found, name="404.html")
f.add("/bueno.png", ctype="image/png", body=photo, name="foto.png")
f.add("/icono.png", ctype="image/png", body=icon, name="icono.png")
f.add("/favicon.ico", ctype="image/x-icon", body=favicon, name="favicon.ico")

# C. A public page pointing at private addresses: none is requested; the favicon of r5.test is the icon.
f.add("/ssrf", ctype="text/html", name="ssrf.html", body=html(
    '<meta property="og:title" content="Página pública">\n'
    '<meta property="og:image" content="http://127.0.0.1:8080/secreto.png">\n'
    '<meta name="twitter:image" content="http://192.168.1.1/router.png">\n'
    '<link rel="image_src" href="http://[::1]/y.png">\n'
    '<link rel="apple-touch-icon" href="http://localhost/t.png">\n'
    '<link rel="icon" href="http://2130706433/i.png">'))
for url in ("http://127.0.0.1:8080/secreto.png", "http://192.168.1.1/router.png", "http://[::1]/y.png",
            "http://localhost/t.png", "http://2130706433/i.png"):
    f.add(url, ctype="image/png", body=photo, name="foto.png")

# D. A redirect to the cloud metadata address: refused with both agents → derived title, favicon.
f.add("/redir-privado", status=302, location="http://169.254.169.254/latest/meta-data/")
f.add("http://169.254.169.254/latest/meta-data/", ctype="text/html", body=html("<title>metadata</title>"), name="metadata.html")

# E. A meta refresh to a LAN address: refused → derived.
f.add("/refresco-privado", ctype="text/html", name="refresco.html", body=html(
    '<meta http-equiv="refresh" content="0; url=http://10.1.2.3/admin">\n<title>Redirigiendo</title>'))
f.add("http://10.1.2.3/admin", ctype="text/html", body=html("<title>Router</title>"), name="router.html")

# F. The user's own LAN page: private addresses are allowed for it.
f.add("http://192.168.1.20/panel", ctype="text/html", name="panel.html", body=html(
    '<meta property="og:title" content="Mi NAS">\n<meta property="og:image" content="/foto.png">'))
f.add("http://192.168.1.20/foto.png", ctype="image/png", body=photo, name="foto.png")

# G. Unreachable host: one request, no browser retry, no favicon.
f.add("https://caido.r5.test/notas/plan-de-trabajo", error="connection refused", kind="unreachable")
f.add("https://caido.r5.test/favicon.ico", error="connection refused", kind="unreachable")

# H. PDFs whose Info Title is junk: the first text line wins.
f.add("/papers/mapreduce.pdf", ctype="application/pdf", name="mapreduce.pdf",
      body=text_pdf(["MapReduce: Simplified Data Processing on Large Clusters", "Jeffrey Dean"], title="rfeet.qrk"))
f.add("/informe.pdf", ctype="application/pdf", name="informe.pdf",
      body=text_pdf(["Informe anual 2025"], title="Microsoft Word - informe_v3.docx"))

# I. ToUnicode bfrange at <FFFFFFFF>.
f.add("/cmap.pdf", ctype="application/pdf", name="cmap.pdf", body=cmap_pdf())

# J. A direct image: its title is the de-slugged file name.
f.add("/fotos/Van_Gogh_-_Starry_Night.jpg", ctype="image/png", body=png(240, 180, (20, 40, 120)), name="starry.png")

# L. YouTube: oEmbed 401 → watch page og:title + og:image.
YT_OEMBED = "https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D"
for vid in ("AAAAAAAAAA1", "jfKfPfyJRdk", "BBBBBBBBBB2"):
    for thumb in ("maxresdefault", "hqdefault"):
        f.add(f"https://i.ytimg.com/vi/{vid}/{thumb}.jpg", status=404, ctype="image/jpeg", body=png(120, 90, (128, 128, 128)),
              name="yt-404.png")
f.add(YT_OEMBED + "AAAAAAAAAA1", status=401, ctype="text/html", body=b"Unauthorized", name="401.txt")
f.add("https://www.youtube.com/watch?v=AAAAAAAAAA1", ctype="text/html; charset=utf-8", name="watch-a.html", body=html(
    '<title>Vídeo sin inserción - YouTube</title>\n'
    '<meta property="og:title" content="Vídeo sin inserción">\n'
    '<meta property="og:image" content="https://i.ytimg.com/vi/AAAAAAAAAA1/sddefault.jpg">\n'
    '<meta property="og:site_name" content="YouTube">'))
f.add("https://i.ytimg.com/vi/AAAAAAAAAA1/sddefault.jpg", ctype="image/png", body=png(640, 480, (200, 30, 30)), name="sddefault.png")
# A live stream whose oEmbed has no title (only the iframe html), thumbnails 404, og:image 404 too.
f.add(YT_OEMBED + "jfKfPfyJRdk", ctype="application/json", name="oembed-live.json",
      body=json.dumps({"type": "video", "version": "1.0", "provider_name": "YouTube",
                       "html": "<iframe src=\"https://www.youtube.com/embed/jfKfPfyJRdk?feature=oembed\"></iframe>"}).encode())
f.add("https://www.youtube.com/watch?v=jfKfPfyJRdk", ctype="text/html; charset=utf-8", name="watch-live.html", body=html(
    '<meta property="og:title" content="lofi hip hop radio 📚 beats to relax/study to">\n'
    '<meta property="og:image" content="https://i.ytimg.com/vi/jfKfPfyJRdk/maxresdefault.jpg?v=6911ace0">'))
f.add("https://i.ytimg.com/vi/jfKfPfyJRdk/maxresdefault.jpg?v=6911ace0", status=404, ctype="image/jpeg",
      body=png(120, 90, (128, 128, 128)), name="yt-404.png")
# oEmbed 404 and a watch page that redirects to the cookie consent page: not a watch page, nothing taken from it.
f.add(YT_OEMBED + "BBBBBBBBBB2", status=404, ctype="text/html", body=b"Not Found", name="404.txt")
f.add("https://www.youtube.com/watch?v=BBBBBBBBBB2", status=302,
      location="https://consent.youtube.com/m?continue=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DBBBBBBBBBB2")
f.add("https://consent.youtube.com/m?continue=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DBBBBBBBBBB2", ctype="text/html",
      name="consent.html", body=html('<meta property="og:title" content="Antes de ir a YouTube">'))

# M. Refresh pages (first visit).
ARTICLE = html('<meta property="og:title" content="Artículo con portada">\n'
               '<meta property="og:description" content="Resumen del artículo">\n'
               '<meta property="og:image" content="/portada.png">')
f.add("/articulo", ctype="text/html", body=ARTICLE, name="articulo.html")
f.add("/portada.png", ctype="image/png", body=png(320, 160, (240, 180, 20)), name="portada.png")
f.add("/cambia", ctype="text/html", name="cambia.html", body=html(
    '<meta property="og:title" content="Página que cambia">\n<meta property="og:image" content="/c.png">'))
f.add("/c.png", ctype="image/png", body=png(200, 100, (90, 20, 160)), name="c.png")
f.write()

later = Fixture(LATER, "Review round 5, the refresh pages later (generated by round5/generate.py): /articulo still declares "
                       "its og:image but the download times out; /cambia has no image any more.")
later.add("/articulo", ctype="text/html", body=ARTICLE, name="articulo.html")
later.add("/portada.png", error="timed out after 8 s", kind="timeout")
later.add("/cambia", ctype="text/html", name="cambia.html", body=html('<meta property="og:title" content="Página que cambia">'))
later.add("/favicon.ico", ctype="image/x-icon", body=favicon, name="favicon.ico")
later.write()
