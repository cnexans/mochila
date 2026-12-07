#!/usr/bin/env python3
"""Generates the `deep` HTTP fixtures: PDFs with deeply nested objects (review round 1 of link previews on Android).

Usage: python3 -I conformance/http/deep/generate.py   (rewrites this directory; deterministic)

CoreGraphics reads objects nested up to 512 levels (a dictionary holding 511 nested arrays) and drops an object nested
deeper as unreadable; both cores must read the same PDFs the same way and never fail a preview because of one:

- anidado.pdf: the /Pages dictionary holds /X with 100 nested arrays (deeper than the Kotlin reader once allowed):
  read normally (Info title, first text line, page 1 rendered).
- limite.pdf: 511 nested arrays in /Pages (a 512-level object): still read.
- excesivo.pdf: 512 nested arrays in /Pages: the page tree cannot be read, so the PDF gives nothing (the previewer
  falls back to the title derived from the URL and the site icon).
- diccionarios.pdf: 511 nested dictionaries in /Pages: still read.
- diccionarios-excesivos.pdf: 512 nested dictionaries in /Pages: nothing.
- info-profunda.pdf: the Info dictionary holds 600 nested arrays: no Info title, the first text line is the title.
- contenido-profundo.pdf: the page's content stream shows its text, then an array nested 600 levels: the first
  line is still read.

Host: deep.test (a reserved test name): nothing here can reach a real server.
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
BASE = "https://deep.test"
HELVETICA = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"


def arrays(n):
    return b"[" * n + b"]" * n


def dicts(n):
    return b"<< /A " * (n - 1) + b"<< >>" + b" >>" * (n - 1)


def pdf(pages_extra=b"", info_extra=b"", content_extra=b"", title=b"Informe anidado", content_prefix=b""):
    content = content_prefix + b"BT /F1 20 Tf 72 720 Td (Primera l\xednea del informe) Tj ET" + content_extra
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1" + pages_extra + b" >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        b"<< /Length " + str(len(content)).encode() + b" >>\nstream\n" + content + b"\nendstream",
        HELVETICA,
        b"<< /Title (" + title + b") /Producer (Lienzo conformance)" + info_extra + b" >>",
    ]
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


FILES = {
    "anidado.pdf": pdf(pages_extra=b" /X " + arrays(100)),
    "limite.pdf": pdf(pages_extra=b" /X " + arrays(511)),
    "excesivo.pdf": pdf(pages_extra=b" /X " + arrays(512)),
    "diccionarios.pdf": pdf(pages_extra=b" /X " + dicts(511)),
    "diccionarios-excesivos.pdf": pdf(pages_extra=b" /X " + dicts(512)),
    "info-profunda.pdf": pdf(info_extra=b" /X " + arrays(600)),
    "contenido-profundo.pdf": pdf(content_extra=b"\n" + arrays(600) + b" pop"),
}


def main():
    exchanges = []
    for name, body in FILES.items():
        (HERE / name).write_bytes(body)
        exchanges.append({"url": f"{BASE}/{name}", "status": 200, "headers": {"content-type": "application/pdf"}, "body": name})
    exchanges.append({"url": f"{BASE}/favicon.ico", "status": 404, "headers": {"content-type": "text/html"}, "body": "404.html"})
    (HERE / "404.html").write_bytes(b"<!DOCTYPE html>\n<title>404</title>\n")
    doc = {"description": "PDFs with deeply nested objects (generate.py)", "exchanges": exchanges}
    (HERE / "exchanges.json").write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
