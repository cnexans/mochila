#!/usr/bin/env python3
"""Generates the `round6` HTTP fixtures (review round 6 of link previews), used by s18_review_round6.

Usage: python3 -I conformance/http/round6/generate.py   (rewrites this directory; deterministic)

- AWS WAF challenge (www.imdb.test, as IMDb answers): HTTP 202 with `x-amzn-waf-action: challenge`, an empty <title>
  and `<noscript><h1>JavaScript is disabled</h1> … verify that you're not a robot`, to both user agents: a bot wall, so
  the title is derived from the URL (never "JavaScript is disabled").
- waf2.test: the same page without the header (202, no title, no Open Graph): still a bot wall.
- waf3.test: 200 with an `awswaf` challenge.js script: a bot wall (marker).
- noscript.test: a real article whose page also has `<noscript><h1>JavaScript is disabled</h1></noscript>`: the <h1>
  outside <noscript> is the title.
- www.reddit.test: `<title>Reddit</title>`, no Open Graph: on /r/programming/ the derived title wins ("Programming ·
  reddit.test"); on the home page the page title stays.
- news.test/seccion/economia: og:title = og:site_name = "Diario Test": the derived title wins.
- stack.test/questions/11227809: Cloudflare 403 to both agents → derived "Questions 11227809 · stack.test".
- Private networks by resolution (`hosts`): nas.example.com → 192.168.1.10 and myserver.tail1234.ts.net →
  100.101.102.103 (Tailscale) are on the user's network, so their pages may use private images; publico.test →
  93.184.216.34 is not (its og:image on 192.168.1.20 is never requested); mixto.test resolves to a public and a private
  address (private: allowed).
- github.test/apple/swift-argument-parser: a page with og:title and og:image (cards deleted / renamed while loading).
- lento.test: a page whose preview is the last of a multi-card fill.

Hosts are reserved test names (.test, example.com): nothing here can reach a real server.
"""
import json
import struct
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent


def png(w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))

    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


WAF = b"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title></title>
<script type="text/javascript">window.awsWafCookieDomainList = [];window.gokuProps = {"key":"AQIDAHjcYu"};</script>
<script src="https://d0.awswaf.test/challenge.js"></script></head>
<body><div id="challenge-container"></div><noscript><h1>JavaScript is disabled</h1>
In order to continue, we need to verify that you're not a robot. This requires JavaScript. Enable JavaScript and then reload the page.</noscript></body></html>
"""
WAF2 = b"""<!DOCTYPE html><html><head><meta charset="utf-8"><title></title></head>
<body><noscript><h1>JavaScript is disabled</h1>Please enable JavaScript to continue.</noscript><div id="c"></div></body></html>
"""
WAF3 = b"""<!DOCTYPE html><html><head><title>Un momento...</title>
<script src="https://token.awswaf.test/abc/challenge.js"></script></head><body></body></html>
"""
NOSCRIPT = """<!DOCTYPE html><html><head><meta charset="utf-8"></head>
<body><noscript><h1>JavaScript is disabled</h1></noscript><main><h1>Artículo real</h1><p>Texto.</p></main></body></html>
""".encode()
REDDIT = b"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>Reddit</title>
<link rel="icon" href="/favicon-32.png" sizes="32x32"></head><body><shreddit-app></shreddit-app></body></html>
"""
NEWS = b"""<!DOCTYPE html><html><head><meta property="og:title" content="Diario Test"><meta property="og:site_name" content="Diario Test">
<meta property="og:image" content="https://news.test/logo.png"></head><body></body></html>
"""
CLOUDFLARE = b"""<!DOCTYPE html><html><head><title>Just a moment...</title></head>
<body><div id="cf-wrapper"><script src="https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1"></script></div></body></html>
"""
NAS = b"""<!DOCTYPE html><html><head><title>NAS de casa</title><meta property="og:image" content="http://192.168.1.10/foto.png"></head><body></body></html>
"""
TAILSCALE = b"""<!DOCTYPE html><html><head><title>Panel del homelab</title><meta property="og:image" content="/captura.png"></head><body></body></html>
"""
PUBLICO = b"""<!DOCTYPE html><html><head><title>Sitio p\xc3\xbablico</title><meta property="og:image" content="http://192.168.1.20/x.png"></head><body></body></html>
"""
MIXTO = b"""<!DOCTYPE html><html><head><title>Wiki interna del equipo</title><meta property="og:image" content="http://10.0.0.5/logo.png"></head><body></body></html>
"""
GITHUB = b"""<!DOCTYPE html><html><head><meta property="og:title" content="GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift">
<meta property="og:site_name" content="GitHub"><meta property="og:image" content="https://opengraph.github.test/repo.png"></head><body></body></html>
"""
LENTO = b"""<!DOCTYPE html><html><head><title>P\xc3\xa1gina lenta</title></head><body></body></html>
"""

BODIES = {
    "waf.html": WAF, "waf2.html": WAF2, "waf3.html": WAF3, "noscript.html": NOSCRIPT, "reddit.html": REDDIT, "news.html": NEWS,
    "cloudflare.html": CLOUDFLARE, "nas.html": NAS, "tailscale.html": TAILSCALE, "publico.html": PUBLICO, "mixto.html": MIXTO,
    "github.html": GITHUB, "lento.html": LENTO, "404.html": b"<!DOCTYPE html>\n<title>404</title>\n",
    "verde.png": png(240, 120, (40, 160, 90)), "azul.png": png(300, 150, (40, 90, 200)), "rojo.png": png(32, 32, (200, 40, 40)),
}

HTML = {"content-type": "text/html; charset=utf-8"}
PNG = {"content-type": "image/png"}


def ex(url, body=None, status=200, headers=None, ua=None):
    e = {"url": url}
    if ua:
        e["ua"] = ua
    e["status"] = status
    e["headers"] = headers or HTML
    if body:
        e["body"] = body
    return e


EXCHANGES = [
    ex("https://www.imdb.test/title/tt0111161/", "waf.html", 202, {**HTML, "x-amzn-waf-action": "challenge"}),
    ex("https://www.imdb.test/favicon.ico", "404.html", 404),
    ex("https://waf2.test/", "waf2.html", 202),
    ex("https://waf2.test/favicon.ico", "404.html", 404),
    ex("https://waf3.test/", "waf3.html"),
    ex("https://waf3.test/favicon.ico", "404.html", 404),
    ex("https://noscript.test/articulo", "noscript.html"),
    ex("https://noscript.test/favicon.ico", "404.html", 404),
    ex("https://www.reddit.test/r/programming/", "reddit.html"),
    ex("https://www.reddit.test/", "reddit.html"),
    ex("https://www.reddit.test/favicon-32.png", "rojo.png", headers=PNG),
    ex("https://news.test/seccion/economia", "news.html"),
    ex("https://news.test/logo.png", "azul.png", headers=PNG),
    ex("https://stack.test/questions/11227809", "cloudflare.html", 403),
    ex("https://stack.test/favicon.ico", "404.html", 404),
    ex("http://nas.example.com/", "nas.html"),
    ex("http://192.168.1.10/foto.png", "verde.png", headers=PNG),
    ex("http://myserver.tail1234.ts.net:8080/", "tailscale.html"),
    ex("http://myserver.tail1234.ts.net:8080/captura.png", "azul.png", headers=PNG),
    ex("https://publico.test/", "publico.html"),
    ex("https://publico.test/favicon.ico", "rojo.png", headers=PNG),
    ex("http://192.168.1.20/x.png", "verde.png", headers=PNG),
    ex("https://mixto.test/", "mixto.html"),
    ex("http://10.0.0.5/logo.png", "verde.png", headers=PNG),
    ex("https://github.test/apple/swift-argument-parser", "github.html"),
    ex("https://opengraph.github.test/repo.png", "azul.png", headers=PNG),
    ex("https://lento.test/", "lento.html"),
    ex("https://lento.test/favicon.ico", "rojo.png", headers=PNG),
]

HOSTS = {
    "nas.example.com": ["192.168.1.10"],
    "myserver.tail1234.ts.net": ["100.101.102.103"],
    "publico.test": ["93.184.216.34"],
    "mixto.test": ["93.184.216.34", "10.0.0.5"],
}


def main():
    for name, body in BODIES.items():
        (HERE / name).write_bytes(body)
    doc = {"description": "Review round 6 of link previews (generate.py)", "hosts": HOSTS, "exchanges": EXCHANGES}
    (HERE / "exchanges.json").write_text(json.dumps(doc, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
