#!/usr/bin/env python3
"""Writes conformance/pdf/files/objindex-*.pdf (docs/SPEC.md «Core additions for Lecturas», A10: `pdf.objindex`).

Cross-reference structures the object index must read the same in both cores: a classic table (inherited boxes and
rotation, an indirect /Annots array, an indirect stream /Length, real numbers, a #-escaped name, a hex string and a
duplicate key in a page dictionary, /Info and /ID), an xref stream with Flate + PNG predictors whose page
dictionaries and /Annots array live in a Flate object stream with an indirect /Length, a hybrid update (table with
/XRefStm and /Prev), broken offsets (of the table, of the objects), a /Prev chain that points at itself, a page tree that contains itself, an
/Annots that is not an array, an xref stream with an unsupported filter, a file without startxref and a trailer
with /Encrypt.

The files are committed: run this only to see how they were made (it reproduces them byte for byte).

Usage: conformance/pdf/make-objindex-pdfs.py conformance/pdf/files
"""
import os
import sys
import zlib

out_dir = sys.argv[1]


def write(name, data):
    with open(os.path.join(out_dir, name), "wb") as f:
        f.write(data)


def classic(objs, trailer_extra=b"", header=b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n"):
    """Objects 1…n in order, a classic xref table and a trailer; returns (bytes, offsets, xref offset)."""
    out = header
    offs = []
    for i, o in enumerate(objs):
        offs.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f\r\n" % (len(objs) + 1)
    for o in offs:
        out += b"%010d 00000 n\r\n" % o
    out += b"trailer\n<< /Size %d /Root 1 0 R%s >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, trailer_extra, x)
    return out, offs, x


CONTENT = b"BT /F1 12 Tf 72 700 Td (Hola) Tj ET"

# 1. Classic table.
table_objs = [
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 600 800] /Rotate 90 >>",
    b"<< /Type /Page /Parent 2 0 R /CropBox [10 20 590 780] /Annots 5 0 R /Contents 7 0 R /Resources << >>"
    b" /Odd#20Name (a\\(b\\)c\\\\) /Hex <feff0041> /Dup 1 /Dup 2 >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.276 841.89] /Rotate -90 /CropBox [700 900 800 1000]"
    b" /Contents 7 0 R >>",
    b"[6 0 R]",
    b"<< /Type /Annot /Subtype /Text /Rect [0 0 1 1] /Contents (hola) >>",
    b"<< /Length 8 0 R >>\nstream\n" + CONTENT + b"\nendstream",
    b"%d" % len(CONTENT),
    b"<< /Title (Prueba) /Producer (make-objindex-pdfs.py) >>",
]
table, _, table_xref = classic(
    table_objs, b" /Info 9 0 R /ID [<0123456789ABCDEF0123456789ABCDEF> <0123456789ABCDEF0123456789ABCDEF>]")
write("objindex-table.pdf", table)

# 2. Xref stream + object stream.
page3 = b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Annots 11 0 R >>"
page4 = b"<< /Type /Page /Parent 2 0 R /CropBox [0 0 150 200] >>"
annots = b"[9 0 R]"
parts = [page3, page4, annots]
numbers = [3, 4, 11]
header = b""
body = b""
for n, p in zip(numbers, parts):
    header += b"%d %d " % (n, len(body))
    body += p + b" "
objstm = zlib.compress(header + body, 9)
out = b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"
offs = {}


def add(n, b):
    global out
    offs[n] = len(out)
    out += b"%d 0 obj\n" % n + b + b"\nendobj\n"


add(1, b"<< /Type /Catalog /Pages 2 0 R >>")
add(2, b"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] >>")
add(5, b"<< /Type /ObjStm /N 3 /First %d /Filter /FlateDecode /Length 10 0 R >>\nstream\n" % len(header)
    + objstm + b"\nendstream")
add(9, b"<< /Type /Annot /Subtype /Highlight /Rect [1 2 3 4] /QuadPoints [1 4 3 4 1 2 3 2] >>")
add(10, b"%d" % len(objstm))
xref_off = len(out)
rows = []


def row(t, a, b):
    rows.append(bytes([t]) + a.to_bytes(4, "big") + b.to_bytes(2, "big"))


row(0, 0, 65535)
row(1, offs[1], 0)
row(1, offs[2], 0)
row(2, 5, 0)
row(2, 5, 1)
row(1, offs[5], 0)
row(1, xref_off, 0)
row(0, 0, 0)
row(0, 0, 0)
row(1, offs[9], 0)
row(1, offs[10], 0)
row(2, 5, 2)
# PNG "Up" predictor (filter byte 2 per row), then Flate.
predicted = b""
prev = bytes(7)
for r in rows:
    predicted += b"\x02" + bytes((r[i] - prev[i]) & 255 for i in range(7))
    prev = r
xs = zlib.compress(predicted, 9)
out += (b"6 0 obj\n<< /Type /XRef /Size 12 /W [1 4 2] /Index [0 12] /Root 1 0 R /Filter /FlateDecode"
        b" /DecodeParms << /Predictor 12 /Columns 7 >> /Length %d >>\nstream\n" % len(xs)) + xs
out += b"\nendstream\nendobj\nstartxref\n%d\n%%%%EOF\n" % xref_off
write("objindex-stream.pdf", out)

# 3. Hybrid: the classic file plus an update whose table has /XRefStm and /Prev.
simple_objs = [
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 600 800] >>",
    b"<< /Type /Page /Parent 2 0 R /CropBox [10 20 590 780] >>",
    b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.276 841.89] >>",
]
simple, _, simple_xref = classic(simple_objs)
data = simple
o7 = len(data)
data += b"7 0 obj\n<< /Type /Annot /Subtype /Text /Rect [1 1 2 2] >>\nendobj\n"
o3 = len(data)
data += b"3 0 obj\n<< /Type /Page /Parent 2 0 R /Annots [7 0 R] /Rotate 180 >>\nendobj\n"
stm = len(data)
r = bytes([1]) + o7.to_bytes(4, "big") + bytes(2)
data += b"8 0 obj\n<< /Type /XRef /Size 9 /W [1 4 2] /Index [7 1] /Length %d >>\nstream\n" % len(r) + r
data += b"\nendstream\nendobj\n"
x = len(data)
data += b"xref\n3 1\n%010d 00000 n\r\n8 1\n%010d 00000 n\r\n" % (o3, stm)
data += b"trailer\n<< /Size 9 /Root 1 0 R /Prev %d /XRefStm %d >>\nstartxref\n%d\n%%%%EOF\n" % (simple_xref, stm, x)
write("objindex-hybrid.pdf", data)

# 4. Broken offsets: bytes inserted after the header shift every object away from where the table says.
write("objindex-broken.pdf", simple[:9] + b"% padding padding padding\n" + simple[9:])

# 4b. The same, with startxref moved along: the table is read but its offsets point at the wrong bytes.
pad = b"% padding padding padding\n"
shifted = simple[:9] + pad + simple[9:]
shifted = shifted[:shifted.rindex(b"startxref")] + b"startxref\n%d\n%%%%EOF\n" % (simple_xref + len(pad))
write("objindex-shifted.pdf", shifted)

# 5. A /Prev chain that points at its own section.
cyc = simple + b"xref\n0 0\ntrailer\n<< /Size 5 /Root 1 0 R /Prev %d >>\nstartxref\n%d\n%%%%EOF\n" % (
    len(simple), len(simple))
write("objindex-prev-cycle.pdf", cyc)

# 6. A page tree that contains itself.
tree, _, _ = classic([
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R 2 0 R] /Count 2 >>",
    b"<< /Type /Page /Parent 2 0 R >>",
])
write("objindex-tree-cycle.pdf", tree)

# 7. /Annots that is not an array.
bad_annots, _, _ = classic([
    b"<< /Type /Catalog /Pages 2 0 R >>",
    b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    b"<< /Type /Page /Parent 2 0 R /Annots 5 >>",
])
write("objindex-annots-number.pdf", bad_annots)

# 8. An xref stream with a filter the index does not decode.
out = b"%PDF-1.5\n"
o1 = len(out)
out += b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n"
o2 = len(out)
out += b"2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n"
xo = len(out)
hexrows = b"".join(b"%02X%08X%04X" % v for v in [(0, 0, 65535), (1, o1, 0), (1, o2, 0), (1, xo, 0)]) + b">"
out += (b"3 0 obj\n<< /Type /XRef /Size 4 /W [1 4 2] /Root 1 0 R /Filter /ASCIIHexDecode /Length %d >>\nstream\n"
        % len(hexrows)) + hexrows + b"\nendstream\nendobj\nstartxref\n%d\n%%%%EOF\n" % xo
write("objindex-filter.pdf", out)

# 9. No startxref at all.
write("objindex-no-startxref.pdf", simple[:simple.rindex(b"startxref")])

# 10. A trailer with /Encrypt (the index reads the structure; it decrypts nothing).
enc, _, _ = classic(simple_objs + [b"<< /Filter /Standard /V 1 /R 2 /O <00> /U <00> /P -4 >>"], b" /Encrypt 5 0 R")
write("objindex-encrypt.pdf", enc)
