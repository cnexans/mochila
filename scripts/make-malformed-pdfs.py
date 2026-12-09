#!/usr/bin/env python3
"""Writes conformance/pdf/files/malformed-*.pdf: small hand-made PDFs with broken cross-references, page trees, counts,
boxes and contents. Both cores must open (or refuse) them exactly as CoreGraphics does; the expected outcomes are in
conformance/pdf/pdf.expected.json (recorded from LibretaCore). The files are committed: run this only to see how they
were made (it reproduces them byte for byte).

Usage: scripts/make-malformed-pdfs.py conformance/pdf/files
"""
import os
import sys

def build(objs, trailer_extra="", startxref_override=None, xref=True, prefix=b"", shift_offsets=0, eof=True):
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offs = []
    for i, body in enumerate(objs):
        offs.append(len(out))
        out += f"{i+1} 0 obj\n".encode() + body + b"\nendobj\n"
    x = len(out)
    if xref:
        out += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n".encode()
        for o in offs: out += f"{o+shift_offsets:010d} 00000 n \n".encode()
        out += f"trailer\n<< /Size {len(objs)+1} /Root 1 0 R {trailer_extra}>>\n".encode()
    out += f"startxref\n{startxref_override if startxref_override is not None else x}\n".encode()
    if eof: out += b"%%EOF\n"
    return prefix + bytes(out)
content = b"BT /F1 24 Tf 72 700 Td (Hola mundo) Tj ET"
def stream(b): return f"<< /Length {len(b)} >>\nstream\n".encode() + b + b"\nendstream"
font = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
def doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>", page=b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>", contents=None, **kw):
    return build([b"<< /Type /Catalog /Pages 2 0 R >>", pages, page, contents if contents is not None else stream(content), font], **kw)

files = {
 "malformed-ok.pdf": doc(),
 "malformed-startxref.pdf": doc(startxref_override=999999),
 "malformed-no-xref.pdf": doc(xref=False, startxref_override=0),
 "malformed-shifted-xref.pdf": doc(shift_offsets=7),
 "malformed-kids-cycle.pdf": doc(pages=b"<< /Type /Pages /Kids [3 0 R 2 0 R] /Count 2 >>"),
 "malformed-count.pdf": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 999999999 >>"),
 "malformed-mediabox.pdf": doc(page=b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 1e308 -1e308] /Rotate 45 /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"),
 "malformed-truncated.pdf": doc(eof=False)[:-40],
}
# /Contents 4 0 R where object 4 is an array holding itself and a stream (object 6).
files["malformed-contents-cycle.pdf"] = build([b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
  b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
  b"[4 0 R 6 0 R]", font, stream(content)])

P = lambda mb=b"/MediaBox [0 0 612 792]", extra=b"", contents=b"/Contents 4 0 R": b"<< /Type /Page /Parent 2 0 R " + mb + b" " + extra + b" /Resources << /Font << /F1 5 0 R >> >> " + contents + b" >>"


def six(page, sixth, pages=b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"):
    return build([b"<< /Type /Catalog /Pages 2 0 R >>", pages, page, stream(content), font, sixth])


def two(pages):
    p2 = b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"
    return build([b"<< /Type /Catalog /Pages 2 0 R >>", pages, P(), stream(content), font, p2])

big = lambda d: ("1" + "0" * d).encode()
more = {
 "count-2": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 2 >>"),
 "count-0": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 0 >>"),
 "count-missing": doc(pages=b"<< /Type /Pages /Kids [3 0 R] >>"),
 "count-3000": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 3000 >>"),
 "mb-neg": doc(page=P(b"/MediaBox [0 0 612 -792]")),
 "mb-huge": doc(page=P(b"/MediaBox [0 0 1e308 792]")),
 "mb-huge2": doc(page=P(b"/MediaBox [0 0 100000 792]")),
 "rot45": doc(page=P(extra=b"/Rotate 45")),
 "mb-missing": doc(page=P(b"")),
 "mb-zero": doc(page=P(b"/MediaBox [0 0 0 0]")),
 "mb-short": doc(page=P(b"/MediaBox [0 0 612]")),
 "contents-num": six(P(contents=b"/Contents [4 0 R 6 0 R]"), b"42"),
 "contents-dangling": doc(page=P(contents=b"/Contents [4 0 R 99 0 R]")),
 "contents-dict": six(P(contents=b"/Contents 6 0 R"), b"<< /A 1 >>"),
 "kids-dangling": doc(pages=b"<< /Type /Pages /Kids [3 0 R 99 0 R] /Count 2 >>"),
 "kids-nonpage": doc(pages=b"<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>"),
 "kids-dup": doc(pages=b"<< /Type /Pages /Kids [3 0 R 3 0 R] /Count 2 >>"),
 "startxref-inside": doc(startxref_override=50),
 "startxref-neg": doc(startxref_override=-5),
 "shift-1": doc(shift_offsets=1),
 "prefix-junk": doc(prefix=b"JUNK\n"),

 "count-less": two(b"<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 1 >>"),
 "count-exact2": two(b"<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 >>"),
 "count-neg": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count -1 >>"),
 "count-real": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 1.0 >>"),
 "count-5": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 5 >>"),
 "count-6": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 6 >>"),
 "count-7": doc(pages=b"<< /Type /Pages /Kids [3 0 R] /Count 7 >>"),
 "mb-e38": doc(page=P(b"/MediaBox [0 0 " + big(38) + b" 792]")),
 "mb-e39": doc(page=P(b"/MediaBox [0 0 " + big(39) + b" 792]")),
 "mb-e20": doc(page=P(b"/MediaBox [0 0 " + big(20) + b" 792]")),
 "mb-exp": doc(page=P(b"/MediaBox [0 0 6.12e2 792]")),
 "mb-name": doc(page=P(b"/MediaBox [0 0 /x 792]")),
 "mb-1e5": doc(page=P(b"/MediaBox [0 0 1e5 792]")),
 "rot-exp": doc(page=P(extra=b"/Rotate 9e1")),
 "rot-90": doc(page=P(extra=b"/Rotate 90")),
 "rot-big": doc(page=P(extra=b"/Rotate " + big(30))),
 "type-missing": build([b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Kids [3 0 R] /Count 1 >>", P(), stream(content), font]),
 "leaf-notype": doc(page=b"<< /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"),
 "nested-cycle": build([b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 >>", P(), stream(content), font, b"<< /Type /Pages /Kids [6 0 R] /Count 1 >>"]),
}
for name, data in more.items():
    files["malformed-" + name + ".pdf"] = data

os.makedirs(sys.argv[1], exist_ok=True)
for name, data in files.items():
    with open(os.path.join(sys.argv[1], name), "wb") as f:
        f.write(data)
