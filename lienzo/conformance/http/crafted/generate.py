#!/usr/bin/env python3
"""Generates the hand-made `crafted` HTTP fixture (edge cases the recorded sites do not cover).

Usage: python3 -I conformance/http/crafted/generate.py   (rewrites this directory; deterministic)

Every URL lives on https://crafted.test (never resolvable, so nothing can reach a real server).
"""
import json
import struct
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
BASE = "https://crafted.test"


def png(width: int, height: int, rgb=(40, 90, 200), alpha: bool = False) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    color_type = 6 if alpha else 2
    pixel = bytes(rgb) + (b"\x80" if alpha else b"")
    raw = b"".join(b"\x00" + pixel * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def ico(png_bytes: bytes, size: int) -> bytes:
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png_bytes), 6 + 16)
    return header + entry + png_bytes


def pdf(lines: list, title: str = None) -> bytes:
    """One Letter page, Helvetica (WinAnsiEncoding); each entry of `lines` is a list of Tj strings on one line."""
    ops = ["BT", "/F1 20 Tf", "72 720 Td"]
    for i, parts in enumerate(lines):
        if i:
            ops.append("0 -28 Td")
        for p in parts:
            ops.append(f"({p}) Tj")
    ops.append("ET")
    content = "\n".join(ops).encode("latin-1")
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        b"<< /Length " + str(len(content)).encode() + b" >>\nstream\n" + content + b"\nendstream",
    ]
    if title:
        objects.append(b"<< /Title (" + title.encode("latin-1") + b") /Producer (Lienzo conformance) >>")
    else:
        objects.append(b"<< /Producer (Lienzo conformance) >>")
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info {len(objects)} 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return bytes(out)


exchanges = []
files = {}


def add(path: str, status: int = 200, ctype: str = None, body: bytes = None, name: str = None, ua: str = None,
        location: str = None, error: str = None):
    e = {"url": BASE + path if path.startswith("/") else path}
    if ua:
        e["ua"] = ua
    if error:
        e["error"] = error
        exchanges.append(e)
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
        files[name] = body
        e["body"] = name
    exchanges.append(e)


def html(head: str, body: str = "", charset: str = "utf-8") -> bytes:
    return f"<!DOCTYPE html>\n<html>\n<head>\n{head}\n</head>\n<body>\n{body}\n</body>\n</html>\n".encode(charset)


icon32 = png(32, 32, (220, 60, 40))
favicon = ico(png(16, 16, (10, 120, 60)), 16)

# 1. PDF without a Title: the first line of text (WinAnsi: \351 = é, \363 = ó).
add("/untitled.pdf", ctype="application/pdf",
    body=pdf([["   "], ["Informe trimestral", " de ventas"], ["Segunda l\\355nea"]]), name="untitled.pdf")
# 1b. PDF served as application/octet-stream but with %PDF- magic and a Title.
add("/descarga?id=7", ctype="application/octet-stream", body=pdf([["Cuerpo"]], title="Gu\\355a de dise\\361o"),
    name="titled.pdf")

# 2. Redirect loop (more than 10 redirects) with both user agents → derived title.
add("/redirect-loop", status=302, location="/redirect-loop")

# 3. Meta refresh chain: only 3 refreshes are followed, so /paso-3 is the page read.
for i in range(4):
    nxt = f"/paso-{i + 1}"
    add("/refresh-chain" if i == 0 else f"/paso-{i}", ctype="text/html",
        body=html(f'<meta http-equiv="Refresh" content="0;URL=\'{nxt}\'">\n<title>Paso {i}</title>'),
        name=f"refresh-{i}.html")

# 4. SVG og:image (rejected) → icons: the largest declared one is missing (404), the next works.
add("/svg-image", ctype="text/html; charset=utf-8", name="svg-image.html", body=html(
    '<meta property="og:title" content="Diagrama &quot;vectorial&quot;">\n'
    '<meta property="og:image" content="/diagram.svg">\n'
    '<link rel="icon" type="image/svg+xml" href="/icon.svg">\n'
    '<link rel="icon" href="/icon-32.png" sizes="32x32">\n'
    '<link rel="shortcut icon" href="/icon-192.png" sizes="192x192">'))
add("/diagram.svg", ctype="image/svg+xml", body=b'<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>',
    name="diagram.svg")
add("/icon-192.png", status=404, ctype="text/html", body=b"<h1>404</h1>", name="404.html")
add("/icon-32.png", ctype="image/png", body=icon32, name="icon-32.png")

# 5. 403 for the default user agent, fine for a browser (the image is fetched with the browser agent too).
add("/blocked-then-ok", status=403, ctype="text/html", ua="default", body=b"<title>Forbidden</title>", name="403.html")
add("/blocked-then-ok", ua="browser", ctype="text/html", name="ok.html", body=html(
    '<meta property="og:title" content="Abierto para navegadores">\n'
    '<meta name="description" content="  Texto   con\n espacios  ">\n'
    '<meta property="og:image" content="https://cdn.crafted.test/cover.png">'))
add("https://cdn.crafted.test/cover.png", ua="browser", ctype="image/png", body=png(300, 200), name="cover.png")

# 6. No meta tags: title from <h1>, image = first large <img> in <main> (2400×300 → downscaled to 1200×150).
add("/article", ctype="text/html", name="article.html", body=html(
    '<meta name="twitter:description" content="Resumen de Twitter">',
    '<header><img src="/logo.png" width="300" height="300"></header>\n'
    '<h1>  Título &amp; <em>más</em>\n cosas </h1>\n'
    '<main>\n<img src="/tiny.png" width="50" height="50">\n<img src="data:image/png;base64,AAAA">\n'
    '<img src="img/grande.png" width="2400" height="300">\n</main>'))
add("/img/grande.png", ctype="image/png", body=png(2400, 300, (250, 200, 0)), name="grande.png")

# 7. windows-1252 declared only by <meta charset>; &#150; is the windows-1252 en dash.
add("/cp1252", ctype="text/html", name="cp1252.html", body=html(
    '<meta charset="windows-1252">\n<title>Café “Lienzo” &#150; menú</title>', charset="cp1252"))

# 8. A direct image link: it is its own preview.
add("/fotos/playa%20azul.png", ctype="image/png", body=png(400, 300, (0, 150, 220)), name="playa.png")

# 9. Another file type: title = file name, icon = /favicon.ico (an ICO).
add("/descargas/archivo-final.zip", ctype="application/zip", body=b"PK\x03\x04 not really a zip", name="archivo.zip")
add("/favicon.ico", ctype="image/x-icon", body=favicon, name="favicon.ico")

# 10. Unreachable with both agents, favicon too → derived title only.
add("https://offline.crafted.test/notas/ideas_para-el_lienzo.html", error="connection refused")
add("https://offline.crafted.test/favicon.ico", error="connection refused")

# 11. <link rel="image_src"> with a protocol-relative URL; no og/twitter image.
add("/image-src", ctype="text/html", name="image-src.html", body=html(
    '<title>Con image_src</title>\n<link rel="image_src" href="//cdn.crafted.test/cover.png">'))
add("https://cdn.crafted.test/cover.png", ctype="image/png", body=png(300, 200), name="cover.png")

for old in HERE.iterdir():
    if old.name not in ("generate.py",):
        old.unlink()
for name, data in files.items():
    (HERE / name).write_bytes(data)
doc = {"description": "Hand-made edge cases on https://crafted.test (generated by generate.py).", "exchanges": exchanges}
(HERE / "exchanges.json").write_text(json.dumps(doc, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
print(f"{len(exchanges)} exchanges, {len(files)} files")
