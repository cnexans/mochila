#!/usr/bin/env python3
"""Trims recorded HTML bodies of conformance/http/<case>/ to what the link previewer reads.

Usage: python3 -I conformance/http/trim_html.py <case dir> [--min-bytes N]

For every *.html body larger than --min-bytes (default 20000) it keeps, byte for byte (the file is handled as
Latin-1, so any charset survives):
  - the <html> and <head> start tags;
  - every <meta> tag, every <link> whose rel mentions icon / image_src / canonical, <title>…</title>, <base>;
  - in the body: the first <h1>…</h1>, and the start tag of the first <article> / <main> with the first ten
    <img> tags inside it.
Scripts, styles, comments and inline SVG are dropped first. Small bodies (bot walls, redirect stubs) are left
untouched: their comments and markup may be what is being tested.

Always replay the case afterwards (LIENZO_HTTP_FIXTURES=<case dir>) and check the preview did not change.
"""
import re
import sys
from pathlib import Path

FLAGS = re.IGNORECASE | re.DOTALL


def trim(html: str) -> str:
    for pattern in (r"<script\b.*?</script\s*>", r"<style\b.*?</style\s*>", r"<!--.*?-->", r"<svg\b.*?</svg\s*>",
                    r"<noscript\b.*?</noscript\s*>"):
        html = re.sub(pattern, "", html, flags=FLAGS)
    head_end = re.search(r"</head\s*>", html, FLAGS)
    head = html[: head_end.start()] if head_end else html
    body = html[head_end.end():] if head_end else ""
    out = ["<!DOCTYPE html>"]
    m = re.search(r"<html\b[^>]*>", html, FLAGS)
    out.append(m.group(0) if m else "<html>")
    m = re.search(r"<head\b[^>]*>", head, FLAGS)
    out.append(m.group(0) if m else "<head>")
    for tag in re.finditer(r"<title\b[^>]*>.*?</title\s*>|<meta\b[^>]*>|<link\b[^>]*>|<base\b[^>]*>", head, FLAGS):
        t = tag.group(0)
        if t.lower().startswith("<link"):
            rel = re.search(r"""rel\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)""", t, FLAGS)
            if not rel or not re.search(r"icon|image_src|canonical", rel.group(1), re.IGNORECASE):
                continue
        out.append(t)
    out.append("</head>")
    m = re.search(r"<body\b[^>]*>", html, FLAGS)
    out.append(m.group(0) if m else "<body>")
    h1 = re.search(r"<h1\b.*?</h1\s*>", body, FLAGS)
    if h1:
        out.append(h1.group(0))
    container = re.search(r"<(article|main)\b[^>]*>", body, FLAGS)
    if container:
        name = container.group(1).lower()
        end = re.search(rf"</{name}\s*>", body[container.end():], FLAGS)
        inner = body[container.end(): container.end() + end.start()] if end else body[container.end():]
        out.append(container.group(0))
        out.extend(img.group(0) for img in list(re.finditer(r"<img\b[^>]*>", inner, FLAGS))[:10])
        out.append(f"</{name}>")
    out.append("</body>")
    out.append("</html>")
    return "\n".join(out) + "\n"


def main() -> None:
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    case = Path(args[0])
    min_bytes = int(args[args.index("--min-bytes") + 1]) if "--min-bytes" in args else 20000
    for f in sorted(case.glob("*.html")):
        data = f.read_bytes()
        if len(data) <= min_bytes:
            continue
        trimmed = trim(data.decode("latin-1")).encode("latin-1")
        f.write_bytes(trimmed)
        print(f"{f}: {len(data)} -> {len(trimmed)} bytes")


if __name__ == "__main__":
    main()
