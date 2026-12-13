#!/usr/bin/env python3
"""Builds the reader conformance inputs (conformance/reader/files/): small synthetic PDFs (a 3-level outline with
named destinations, page labels and links; two columns; rotated and cropped pages; ligatures; a scanned-like page
with no text) and EPUB 2 / EPUB 3 samples full of things the sanitizer must handle. Deterministic (fixed zip dates,
no randomness), stdlib only. Usage: make-reader-fixtures.py [--out DIR] [--check]
"""
import argparse
import io
import os
import struct
import sys
import zipfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "conformance", "reader", "files")


# ---------------------------------------------------------------- PDF


class PDF:
    """Objects by explicit number, so cross references can be written before the target exists."""

    def __init__(self):
        self.objects = {}

    def set(self, num, body):
        self.objects[num] = body if isinstance(body, bytes) else body.encode("latin-1")

    def stream(self, num, data, extra="", compress=True):
        if compress:
            data = zlib.compress(data, 9)
            extra = "/Filter /FlateDecode " + extra
        self.set(num, b"<< /Length %d %s>>\nstream\n" % (len(data), extra.encode()) + data + b"\nendstream")

    def bytes(self, root=1, info=None):
        out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        size = max(self.objects) + 1
        offsets = {}
        for n in sorted(self.objects):
            offsets[n] = len(out)
            out += b"%d 0 obj\n" % n + self.objects[n] + b"\nendobj\n"
        xref = len(out)
        out += b"xref\n0 %d\n0000000000 65535 f \n" % size
        for n in range(1, size):
            out += (b"%010d 00000 n \n" % offsets[n]) if n in offsets else b"0000000000 65535 f \n"
        trailer = b"<< /Size %d /Root %d 0 R" % (size, root)
        if info:
            trailer += b" /Info %d 0 R" % info
        out += b"trailer\n" + trailer + b" >>\nstartxref\n%d\n%%%%EOF\n" % xref
        return bytes(out)


def lit(s):
    """A PDF literal string from cp1252 text."""
    b = s.encode("cp1252")
    return b"(" + b.replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)") + b")"


def text_string(s):
    try:
        s.encode("ascii")
        return lit(s).decode("latin-1")
    except UnicodeEncodeError:
        return "<FEFF" + s.encode("utf-16-be").hex().upper() + ">"


def lines_ops(font, size, x, y, lines, leading=None):
    leading = leading or size * 1.3
    ops = [b"BT /%s %g Tf %g TL %g %g Td" % (font.encode(), size, leading, x, y)]
    for i, line in enumerate(lines):
        ops.append(lit(line) + (b" Tj" if i == 0 else b" '"))
    ops.append(b"ET")
    return b"\n".join(ops)


HELV = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
TIMES = "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding /WinAnsiEncoding >>"


def outline_pdf():
    """6 pages; outline 3 levels deep (explicit, named-string and name destinations, a GoTo action, an entry without
    destination); page labels i, ii, 1, 2, 3, Ap-A; links (GoTo, URI, Named) on the third page."""
    p = PDF()
    pages = list(range(10, 16))
    contents = list(range(20, 26))
    p.set(4, HELV)
    texts = [
        ["Prólogo", "Este libro de prueba tiene un esquema de tres niveles."],
        ["Índice", "Parte I, capítulo 1, capítulo 2, parte II, apéndice."],
        ["1. Introducción", "El campo eléctrico se mide en voltios por metro.", "", "", "", "", "", "",
         "1.1 Motivación", "La motivación aparece más abajo en la página."],
        ["Capítulo 2: Métodos", "Medimos el campo eléctrico con una sonda."],
        ["Parte II", "Segunda parte del libro."],
        ["Apéndice A", "Tablas y constantes."],
    ]
    for i, n in enumerate(pages):
        annots = " /Annots [40 0 R 41 0 R 42 0 R]" if i == 2 else ""
        p.set(n, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents %d 0 R%s >>"
              % (contents[i], annots))
        p.stream(contents[i], lines_ops("F1", 14, 72, 760, texts[i], 20))
    p.set(2, "<< /Type /Pages /Kids [%s] /Count 6 >>" % " ".join("%d 0 R" % n for n in pages))
    # Outline.
    p.set(3, "<< /Type /Outlines /First 50 0 R /Last 54 0 R /Count 3 >>")
    def entry(num, title, parent, dest="", prev=None, nxt=None, first=None, last=None, count=0):
        s = "<< /Title %s /Parent %d 0 R %s" % (text_string(title), parent, dest)
        if prev: s += " /Prev %d 0 R" % prev
        if nxt: s += " /Next %d 0 R" % nxt
        if first: s += " /First %d 0 R /Last %d 0 R /Count %d" % (first, last, count)
        p.set(num, s + " >>")
    entry(50, "Parte I · Fundamentos", 3, "/Dest [10 0 R /Fit]", nxt=54, first=51, last=53, count=3)
    entry(51, "1. Introducción", 50, "/Dest [12 0 R /XYZ 72 780 0]", nxt=53, first=52, last=52, count=1)
    entry(52, "1.1 Motivación", 51, "/Dest (sec-1-1)")
    entry(53, "Capítulo 2: Métodos", 50, "/A << /S /GoTo /D [13 0 R /FitH 600] >>", prev=51)
    entry(54, "Parte II", 3, "/Dest [14 0 R /Fit]", prev=50, nxt=56, first=55, last=55, count=1)
    entry(55, "Apéndice A", 54, "/Dest /apA")
    entry(56, "Sin destino aquí", 3, "", prev=54)
    p.set(3, "<< /Type /Outlines /First 50 0 R /Last 56 0 R /Count 3 >>")
    # Named destinations: a name tree (strings) and the catalog's /Dests dictionary (names).
    p.set(30, "<< /Names [(sec-1-1) [12 0 R /XYZ 72 540 null]] >>")
    p.set(31, "<< /apA [15 0 R /XYZ null 700 null] >>")
    # Links on page 3.
    p.set(40, "<< /Type /Annot /Subtype /Link /Rect [72 100 200 120] /Dest [14 0 R /Fit] >>")
    p.set(41, "<< /Type /Annot /Subtype /Link /Rect [72 130 200 150] /A << /S /URI /URI (https://example.com/libro) >> >>")
    p.set(42, "<< /Type /Annot /Subtype /Link /Rect [300 100 400 120] /A << /S /Named /N /NextPage >> >>")
    p.set(1, "<< /Type /Catalog /Pages 2 0 R /Outlines 3 0 R /Names << /Dests 30 0 R >> /Dests 31 0 R "
             "/PageLabels << /Nums [0 << /S /r >> 2 << /S /D >> 5 << /S /A /P (Ap-) >>] >> >>")
    p.set(5, "<< /Title (Esquema de prueba) /Producer (Lecturas reader fixtures) >>")
    return p.bytes(1, 5)


def columns_pdf():
    """One page with a heading across the page and two columns of Times 10 pt, the left column drawn first."""
    p = PDF()
    p.set(4, TIMES)
    p.set(6, HELV)
    left = ["El electromagnetismo estudia el campo", "eléctrico y el campo magnético como", "dos caras de un mismo fenómeno. La",
            "ley de Coulomb describe la fuerza entre", "cargas en reposo; la de Ampère, entre", "corrientes. Faraday mostró que un",
            "campo magnético variable induce un", "campo eléctrico."]
    right = ["Maxwell unificó estas leyes en cuatro", "ecuaciones. El campo eléctrico y el", "magnético se propagan juntos como una",
             "onda a la velocidad de la luz. El", "electromagnetismo explica la luz, la", "radio y los imanes de la cocina."]
    ops = [b"BT /F2 16 Tf 72 780 Td " + lit("Electromagnetismo en dos columnas") + b" Tj ET",
           lines_ops("F1", 10, 72, 740, left, 13), lines_ops("F1", 10, 310, 740, right, 13)]
    p.stream(20, b"\n".join(ops))
    p.set(10, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R /F2 6 0 R >> >> /Contents 20 0 R >>")
    p.set(2, "<< /Type /Pages /Kids [10 0 R] /Count 1 >>")
    p.set(1, "<< /Type /Catalog /Pages 2 0 R >>")
    return p.bytes(1)


def rotated_pdf():
    """Page 1: crop box offset; pages 2–4: /Rotate 90, 180, 270; page 5: text rotated 30° by its text matrix."""
    p = PDF()
    p.set(4, HELV)
    kids = []
    specs = [(0, "/CropBox [20 30 575 812]"), (90, ""), (180, ""), (270, ""), (0, "")]
    for i, (rot, extra) in enumerate(specs):
        n, c = 10 + i, 20 + i
        kids.append(n)
        if i == 4:
            ops = b"BT /F1 12 Tf 0.866 0.5 -0.5 0.866 100 400 Tm " + lit("Texto girado treinta grados") + b" Tj ET"
        else:
            ops = lines_ops("F1", 12, 72, 760, ["Página girada %d grados" % rot, "Segunda línea de la página."], 16)
        p.stream(c, ops)
        p.set(n, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] %s /Rotate %d /Resources << /Font << /F1 4 0 R >> >> /Contents %d 0 R >>"
              % (extra, rot, c))
    p.set(2, "<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % k for k in kids), len(kids)))
    p.set(1, "<< /Type /Catalog /Pages 2 0 R >>")
    return p.bytes(1)


def ligatures_pdf():
    """Ligature glyphs: Times-Roman with /Differences (codes 1, 2 = /fi, /fl, from the glyph names) and Helvetica
    with a /ToUnicode CMap (ASCII identity, code 3 = «ff», code 4 = U+FB03 «ffi»; widths from the core-14 metrics, where the
    codes without a glyph measure the 500 fallback)."""
    p = PDF()
    p.set(4, "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding "
             "/Differences [1 /fi /fl] >> >>")
    cmap = (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Lig def\n"
            b"1 begincodespacerange <00> <FF> endcodespacerange\n"
            b"1 beginbfrange <20> <7E> <0020> endbfrange\n"
            b"2 beginbfchar <03> <00660066> <04> <FB03> endbfchar\nendcmap CMapName currentdict /CMap defineresource pop end end\n")
    p.stream(7, cmap)
    p.set(6, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding /ToUnicode 7 0 R >>")
    ops = (b"BT /F1 14 Tf 72 760 Td (La o\\001cina del \\002ujo es e\\001ciente.) Tj ET\n"
           b"BT /F2 14 Tf 72 730 Td (E\\003ecto o\\004cial: su\\003ijo.) Tj ET")
    p.stream(20, ops)
    p.set(10, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R /F2 6 0 R >> >> /Contents 20 0 R >>")
    p.set(2, "<< /Type /Pages /Kids [10 0 R] /Count 1 >>")
    p.set(1, "<< /Type /Catalog /Pages 2 0 R >>")
    return p.bytes(1)


def scanned_pdf():
    """Page 1: only an image (a scanned-like page, no text); page 2: text."""
    p = PDF()
    p.set(4, HELV)
    w, h = 40, 56
    raw = bytes(((x * 5 + y * 3) % 256) for y in range(h) for x in range(w))
    p.stream(8, raw, "/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceGray /BitsPerComponent 8 " % (w, h))
    p.stream(20, b"q 595 0 0 842 0 0 cm /Im1 Do Q")
    p.stream(21, lines_ops("F1", 12, 72, 760, ["Página con texto después del escaneo."]))
    p.set(10, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /XObject << /Im1 8 0 R >> >> /Contents 20 0 R >>")
    p.set(11, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 21 0 R >>")
    p.set(2, "<< /Type /Pages /Kids [10 0 R 11 0 R] /Count 2 >>")
    p.set(1, "<< /Type /Catalog /Pages 2 0 R >>")
    return p.bytes(1)


# ---------------------------------------------------------------- EPUB


def png(w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))


def zip_bytes(entries):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, data in entries:
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED if name == "mimetype" else zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, data)
    return buf.getvalue()


CONTAINER = ('<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
             '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
XHTML = 'xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"'
TINY_PNG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC"


def epub3():
    ch1 = f'''<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html {XHTML} xml:lang="es" lang="es">
<head>
  <title>Capítulo 1</title>
  <meta charset="utf-8"/>
  <meta http-equiv="refresh" content="0; url=https://example.com/"/>
  <link rel="stylesheet" type="text/css" href="estilo.css"/>
  <link rel="stylesheet" href="https://example.com/remoto.css"/>
  <style>@import url("https://example.com/x.css"); p {{ color: red }}</style>
  <style>h1 {{ background: url(img/portada.png) }} .r {{ background: url('http://example.com/a.png') }}</style>
  <script>alert("hola")</script>
</head>
<body onload="robar()" class="cuerpo">
  <h1 id="c1">Capítulo 1. El comienzo</h1>
  <p onclick="x()" style="color: blue; background: url(http://example.com/t.png)">Había&nbsp;una vez un río &mdash; y un año
     de lluvias.</p>
  <p>Texto con <![CDATA[a < b & c]]> en CDATA.</p>
  <script type="text/javascript">document.write("no")</script>
  <noscript><p>Activá JavaScript</p></noscript>
  <p><img src="img/portada.png" alt="Portada"/><img src="https://example.com/rastreo.gif" alt=""/><img src="{TINY_PNG}" alt="punto"/></p>
  <p><img srcset="img/portada.png 1x, https://example.com/grande.png 2x" alt="set"/></p>
  <p><a href="cap2.xhtml#sec2">Ir a la sección 2</a> · <a href="https://example.com/">enlace remoto</a> ·
     <a href="javascript:alert(1)">malo</a> · <a href="#c1" ping="https://example.com/ping">arriba</a></p>
  <iframe src="https://example.com/"><p>marco</p></iframe>
  <form action="https://example.com/"><input type="text" value="x"/><button>Enviar</button></form>
  <object data="peli.swf"><embed src="peli.swf"/></object>
  <style>.tarde {{ color: green }}</style>
  <epub:switch><epub:case required-namespace="http://www.w3.org/1998/Math/MathML"><math xmlns="http://www.w3.org/1998/Math/MathML"><mi>x</mi></math></epub:case><epub:default><p>x al cuadrado</p></epub:default></epub:switch>
  <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 10" width="10" height="10">
    <script>alert(2)</script>
    <rect x="0" y="0" width="10" height="10" fill="red" onmouseover="y()"><animate attributeName="x" to="5" dur="1s"/></rect>
    <image xlink:href="https://example.com/i.png" width="5" height="5"/>
    <image xlink:href="img/portada.png" width="5" height="5"/>
    <foreignObject><p>fuera</p></foreignObject>
    <text x="1" y="8">SVG</text>
  </svg>
  <math xmlns="http://www.w3.org/1998/Math/MathML" display="block"><mrow><mi>E</mi><mo>=</mo><mi>m</mi><msup><mi>c</mi><mn>2</mn></msup></mrow></math>
  <custom-tag data-x="1">Elemento desconocido con <em>énfasis</em>.</custom-tag>
  <base href="https://example.com/"/>
</body>
</html>
'''
    ch2 = f'''<?xml version="1.0" encoding="utf-8"?>
<html {XHTML}>
<head><title>Capítulo 2</title><link rel="stylesheet" href="estilo.css"/></head>
<body>
  <section epub:type="chapter">
    <h2 id="sec2">Capítulo 2 — La travesía</h2>
    <p>El campo eléctrico de la tormenta crecía.   Cruzamos
       el río al amanecer.</p>
    <h3 id="sub">2.1 Detalle</h3>
    <p>Un <ruby>漢<rt>kan</rt></ruby> y un emoji 😀 en el texto.</p>
    <table><tr><td>uno</td><td>dos</td></tr></table>
    <ul><li>primero</li><li>segundo</li></ul>
  </section>
</body>
</html>
'''
    notes = f'''<?xml version="1.0" encoding="utf-8"?>
<html {XHTML}><head><title>Notas</title></head><body><aside epub:type="footnote" id="n1"><p>Una nota al pie.</p></aside></body></html>
'''
    ch3 = f'''<?xml version="1.0" encoding="utf-8"?>
<html {XHTML}><head><title>Epílogo</title></head>
<body><h1>Epílogo</h1><p>El niño contó un año entero; el ano no aparece. Campo eléctrico, otra vez.</p>
<p>Fin del <span>campo</span> <span>eléctrico</span>.</p></body></html>
'''
    nav = f'''<?xml version="1.0" encoding="utf-8"?>
<html {XHTML}><head><title>Índice</title></head><body>
<nav epub:type="toc" id="toc"><h1>Índice</h1><ol>
  <li><span>Parte primera</span><ol>
    <li><a href="cap1.xhtml">Capítulo 1. El comienzo</a></li>
    <li><a href="cap2.xhtml#sec2">Capítulo 2 — La travesía</a><ol><li><a href="cap2.xhtml#sub">2.1 Detalle</a></li></ol></li>
  </ol></li>
  <li><a href="cap3.xhtml">Epílogo</a></li>
  <li><a href="notas.xhtml#n1">Notas</a></li>
  <li><a href="https://example.com/">Remoto</a></li>
</ol></nav>
<nav epub:type="landmarks"><ol><li><a href="cap1.xhtml">Inicio</a></li></ol></nav>
</body></html>
'''
    css = ('@import url("https://example.com/remoto.css");\n@import "extra.css";\n'
           'body { font-family: serif; background: url(img/portada.png) }\n'
           '.malo { background-image: url(http://example.com/x.png); }\n'
           '.set { background-image: image-set("img/portada.png" 1x, "https://example.com/y.png" 2x); }\n'
           '@font-face { font-family: Libro; src: url(fuentes/libro.otf) }\n'
           '/* url(http://example.com/comentario.png) se copia */\n')
    svg = ('<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><script>alert(3)</script>'
           '<circle cx="2" cy="2" r="2" fill="blue" onclick="z()"/></svg>')
    opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id" xml:lang="es">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:uuid:3b1f0d4e-reader-epub3</dc:identifier>
<dc:title>Muestra EPUB 3</dc:title><dc:creator>Autora de Prueba</dc:creator><dc:language>es</dc:language></metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="c1" href="cap1.xhtml" media-type="application/xhtml+xml" properties="svg mathml"/>
<item id="c2" href="cap2.xhtml" media-type="application/xhtml+xml"/>
<item id="notas" href="notas.xhtml" media-type="application/xhtml+xml"/>
<item id="c3" href="cap3.xhtml" media-type="application/xhtml+xml"/>
<item id="css" href="estilo.css" media-type="text/css"/>
<item id="css2" href="extra.css" media-type="text/css"/>
<item id="img" href="img/portada.png" media-type="image/png" properties="cover-image"/>
<item id="fig" href="img/figura.svg" media-type="image/svg+xml"/>
<item id="font" href="fuentes/libro.otf" media-type="font/otf"/>
</manifest>
<spine><itemref idref="c1"/><itemref idref="c2"/><itemref idref="notas" linear="no"/><itemref idref="c3"/></spine>
</package>
'''
    enc = ('<?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" '
           'xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>'
           '<enc:CipherData><enc:CipherReference URI="OEBPS/fuentes/libro.otf"/></enc:CipherData></enc:EncryptedData></encryption>')
    return zip_bytes([
        ("mimetype", b"application/epub+zip"), ("META-INF/container.xml", CONTAINER.encode()), ("META-INF/encryption.xml", enc.encode()),
        ("OEBPS/content.opf", opf.encode()), ("OEBPS/nav.xhtml", nav.encode()), ("OEBPS/cap1.xhtml", ch1.encode()),
        ("OEBPS/cap2.xhtml", ch2.encode()), ("OEBPS/notas.xhtml", notes.encode()), ("OEBPS/cap3.xhtml", ch3.encode()),
        ("OEBPS/estilo.css", css.encode()), ("OEBPS/extra.css", b"p { margin: 0 }\n"), ("OEBPS/img/portada.png", png(6, 9, (40, 90, 160))),
        ("OEBPS/img/figura.svg", svg.encode()), ("OEBPS/fuentes/libro.otf", bytes(range(64))),
    ])


def epub2():
    c1 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>I</title></head>
<body>
<h2>Capítulo I: Macondo</h2>
<p class=primero>Muchos años después, frente al pelotón de fusilamiento, el coronel & su padre<br>recordaban el hielo.
<p align=center checked>Segundo párrafo sin cerrar &aacute;rbol &foo; fin.
<div><p>Dentro de un div</div>
</span>
<P>Mayúsculas</P>
</body>
</html>
'''
    c2 = '''<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>II</title></head>
<body><h2 id="c2">Capítulo II. La peste del insomnio</h2><p>Aureliano &eacute;l y Jos&eacute; Arcadio.</p>
<p id="medio">En el medio del capítulo.</p></body></html>
'''
    c3 = b'\xff\xfe\x00<html><body><p>\xc3\x28 no es UTF-8 v\xe1lido</p></body></html>'
    c5 = ('<html xmlns="http://www.w3.org/1999/xhtml"><body>' + "<div>" * 300 + "demasiado profundo" + "</div>" * 300 + "</body></html>").encode()
    c4 = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>III</title></head><body><h2>Capítulo III</h2><p>Final del libro.</p></body></html>
'''
    ncx = '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>Muestra</text></docTitle><navMap>
<navPoint id="p1" playOrder="1"><navLabel><text>Primera parte</text></navLabel><content src="texto/c1.xhtml"/>
  <navPoint id="n1" playOrder="2"><navLabel><text>Capítulo I: Macondo</text></navLabel><content src="texto/c1.xhtml"/></navPoint>
  <navPoint id="n2" playOrder="3"><navLabel><text>Capítulo II. La peste del insomnio</text></navLabel><content src="texto/c2.xhtml#c2"/>
    <navPoint id="n2b" playOrder="4"><navLabel><text>En el medio</text></navLabel><content src="texto/c2.xhtml#medio"/></navPoint>
  </navPoint>
</navPoint>
<navPoint id="n3" playOrder="5"><navLabel><text>  Ilegible  </text></navLabel><content src="texto/c3.xhtml"/></navPoint>
<navPoint id="n4" playOrder="6"><navLabel><text>Capítulo III</text></navLabel><content src="texto/c4.xhtml"/></navPoint>
<navPoint id="n6" playOrder="7"><navLabel><text>Demasiado profundo</text></navLabel><content src="texto/c5.xhtml"/></navPoint>
<navPoint id="n5" playOrder="8"><navLabel><text></text></navLabel><content src="texto/falta.xhtml"/></navPoint>
</navMap></ncx>
'''
    opf = '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf"><dc:identifier id="id">reader-epub2</dc:identifier>
<dc:title>Muestra EPUB 2</dc:title><dc:creator opf:role="aut">Autor de Prueba</dc:creator><dc:language>es</dc:language></metadata>
<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="c1" href="texto/c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="texto/c2.xhtml" media-type="application/xhtml+xml"/>
<item id="c3" href="texto/c3.xhtml" media-type="application/xhtml+xml"/><item id="c4" href="texto/c4.xhtml" media-type="application/xhtml+xml"/>
<item id="c5" href="texto/c5.xhtml" media-type="application/xhtml+xml"/></manifest>
<spine toc="ncx"><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/><itemref idref="c4"/><itemref idref="c5"/></spine>
</package>
'''
    return zip_bytes([
        ("mimetype", b"application/epub+zip"), ("META-INF/container.xml", CONTAINER.encode()), ("OEBPS/content.opf", opf.encode()),
        ("OEBPS/toc.ncx", ncx.encode()), ("OEBPS/texto/c1.xhtml", c1.encode()), ("OEBPS/texto/c2.xhtml", c2.encode()),
        ("OEBPS/texto/c3.xhtml", c3), ("OEBPS/texto/c4.xhtml", c4.encode()), ("OEBPS/texto/c5.xhtml", c5),
    ])


FILES = {
    "esquema.pdf": outline_pdf, "columnas.pdf": columns_pdf, "girado.pdf": rotated_pdf, "ligaduras.pdf": ligatures_pdf,
    "escaneado.pdf": scanned_pdf, "muestra3.epub": epub3, "muestra2.epub": epub2,
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=OUT)
    ap.add_argument("--check", action="store_true", help="exit 1 when a committed fixture differs from what this script builds")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    stale = []
    for name, build in FILES.items():
        data = build()
        path = os.path.join(a.out, name)
        if a.check:
            try:
                with open(path, "rb") as f:
                    if f.read() != data:
                        stale.append(name)
            except FileNotFoundError:
                stale.append(name)
        else:
            with open(path, "wb") as f:
                f.write(data)
    if stale:
        sys.exit("make-reader-fixtures: stale " + ", ".join(stale))


if __name__ == "__main__":
    main()
