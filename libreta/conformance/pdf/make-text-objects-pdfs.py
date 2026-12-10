#!/usr/bin/env python3
"""Writes conformance/pdf/files/text-objects-*.pdf (review round 5): pages whose text comes in many text objects
(`BT … ET`), as macOS Quartz writes them (one object per word at an absolute `Tm`, no space glyphs) and as CoreGraphics
writes style runs (Libreta's own PDF export: «Ley de **Gauss**» = two objects on one baseline), plus the edge cases of
the rule «a text object continues the line before its BT when it starts on it» (Td-placed objects, an empty object in
between, text shown before any placement, superscripts, T* in between, a page whose first object has no line before
it). The files are committed: run this only to see how they were made (it reproduces them byte for byte).

Usage: conformance/pdf/make-text-objects-pdfs.py conformance/pdf/files
"""
import os
import sys

out_dir = sys.argv[1]


def pdf(content, font=b"<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"):
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /TT1 4 0 R /F 4 0 R >> >> /Contents 5 0 R >>",
            font,
            b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream"]
    out = b"%PDF-1.4\n"
    offs = []
    for i, o in enumerate(objs):
        offs.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offs:
        out += b"%010d 00000 n \n" % o
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    return out


def write(name, content):
    with open(os.path.join(out_dir, name + ".pdf"), "wb") as f:
        f.write(pdf(content))


def quartz_line(words, y, x0=72.0, advance=6.0):
    """One object per word at an absolute Tm (font size 1, matrix scale 10), no space glyphs: Quartz."""
    out = b""
    x = x0
    for w in words:
        out += b"BT\n/TT1 1 Tf\n10 0 0 10 %.2f %.2f Tm\n(%s) Tj\nET\n" % (x, y, w)
        x += advance * (len(w) + 1)
    return out


# Quartz: «La energía es la capacidad» / «de realizar un trabajo.» (two lines, 12 pt apart), a heading, and a footnote
# marker raised by 3 pt (stays on its line).
q = b"q 1 0 0 1 0 0 cm\n"
q += quartz_line([b"Licencia"], 740)
q += quartz_line([b"La", b"energ\xeda", b"es", b"la", b"capacidad"], 710)
q += b"BT\n/TT1 1 Tf\n6 0 0 6 380 713 Tm\n(1) Tj\nET\n"
q += quartz_line([b"de", b"realizar", b"un", b"trabajo."], 698)
q += quartz_line([b"ESTA", b"LICENCIA", b"CONTIENE", b"UN", b"SUPLEMENTO", b"JURISDICCIONAL"], 660)
q += b"Q\n"
write("text-objects-quartz", q)

# CoreGraphics style runs (as in a Libreta export): the heading «Ley de **Gauss**» and the body «El flujo
# **eléctrico** a través de una superficie» on two baselines, each run its own object at an absolute Tm.
cg = b""
cg += b"BT\n/F 1 Tf\n22.4 0 0 22.4 0 288 Tm\n[(Le)(y)( )(d)(e)( )] TJ\nET\n"
cg += b"BT\n/F 1 Tf\n22.4 0 0 22.4 72.78 288 Tm\n[(Ga)(u)(s)(s)] TJ\nET\n"
cg += b"BT\n/F 1 Tf\n14 0 0 14 0 256 Tm\n[(El )(flujo )] TJ\nET\n"
cg += b"BT\n/F 1 Tf\n14 0 0 14 52.1 256 Tm\n[(el)(\xe9)(ctrico)] TJ\nET\n"
cg += b"BT\n/F 1 Tf\n14 0 0 14 118.4 256 Tm\n[( a trav\xe9s de una superficie)] TJ\nET\n"
cg += b"BT\n/F 1 Tf\n14 0 0 14 0 238 Tm\n[(cerrada.)] TJ\nET\n"
write("text-objects-runs", cg)

# Edge cases, font size 12 at identity matrices.
e = b""
e += b"BT\n/F 12 Tf\n72 700 Td\n(Uno) Tj\nET\n"            # first object: no line before it
e += b"BT\n/F 12 Tf\n120 700 Td\n(dos) Tj\nET\n"           # Td on the same baseline: continues «Uno dos»
e += b"BT\nET\n"                                           # an empty object keeps the line before it
e += b"BT\n/F 12 Tf\n160 703 Td\n(tres) Tj\nET\n"          # 3 pt up (< 6): same line
e += b"BT\n/F 12 Tf\n72 680 Td\n(cuatro) Tj\n0 -14 Td\n(cinco) Tj\nET\n"   # a new line, then Td inside the object
e += b"BT\n/F 12 Tf\n130 666 Td\n(seis) Tj\nET\n"          # continues «cinco seis» (the object before ended at 666)
e += b"BT\n/F 12 Tf\n14 TL\n72 640 Td\n(siete) Tj\nT*\n(ocho) Tj\nET\n"    # T*: the line's y is unknown
e += b"BT\n/F 12 Tf\n72 626 Td\n(nueve) Tj\nET\n"          # after an unknown line: the usual rule (|ty| > 6 → new line)
e += b"BT\n/F 12 Tf\n(diez) Tj\n72 600 Td\n(once) Tj\nET\n"  # text before any placement: y = 0, a new line
e += b"BT\n/F 12 Tf\n1 0 0 1 72 600 Tm\n(doce ) Tj\nET\n"    # Tm on the line of «once», ends in a space: no extra space
e += b"BT\n/F 12 Tf\n1 0 0 1 72 600 Tm\n(trece) Tj\nET\n"
write("text-objects-edges", e)
