#!/usr/bin/env python3
"""Writes conformance/pdf/files/malformed-leaf-*.pdf and the other review-round-3 malformations (2026-12-09): which
kids of the page tree are pages, `-0` generations, damaged Flate content and damaged /Encrypt entries. Found by
differential fuzzing of both cores against CoreGraphics; the expected outcomes are recorded from LibretaCore (which
asks CoreGraphics). The files are committed: run this only to see how they were made (it reproduces them byte for byte).

Usage: conformance/pdf/make-malformed-leaf-pdfs.py conformance/pdf/files
"""
import os
import sys
import zlib


def build(objs, trailer_extra=""):
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offs = []
    for i, body in enumerate(objs):
        offs.append(len(out))
        out += f"{i+1} 0 obj\n".encode() + body + b"\nendobj\n"
    x = len(out)
    out += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n".encode()
    for o in offs:
        out += f"{o:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objs)+1} /Root 1 0 R {trailer_extra}>>\n".encode()
    out += f"startxref\n{x}\n%%EOF\n".encode()
    return bytes(out)


content = b"BT /F1 24 Tf 72 700 Td (Hola mundo) Tj ET"
def stream(b, extra=b""): return b"<< /Length " + str(len(b)).encode() + b" " + extra + b" >>\nstream\n" + b + b"\nendstream"
font = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
body = b"/MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R"
pages = b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"


def leaf(head, objs_extra=(), contents=None, pages_obj=pages, trailer_extra=""):
    page = b"<< " + head + b" " + body + b" >>"
    return build([b"<< /Type /Catalog /Pages 2 0 R >>", pages_obj, page, contents or stream(content), font, *objs_extra],
                 trailer_extra)


files = {
    "leaf-page-no-parent": leaf(b"/Type /Page"),
    "leaf-notype-no-parent": leaf(b""),
    "leaf-xobject-parent": leaf(b"/Type /XObject /Parent 2 0 R"),
    "leaf-font-parent": leaf(b"/Type /Font /Parent 2 0 R"),
    "leaf-pages-parent": leaf(b"/Type /Pages /Parent 2 0 R"),
    "leaf-parent-null": leaf(b"/Type /Page /Parent null"),
    "leaf-parent-int": leaf(b"/Type /Page /Parent 7"),
    "leaf-parent-dangling": leaf(b"/Type /Page /Parent 99 0 R"),
    "leaf-parent-font": leaf(b"/Type /Page /Parent 5 0 R"),
    "leaf-parent-self": leaf(b"/Type /Page /Parent 3 0 R"),
    "leaf-parent-array": leaf(b"/Type /Page /Parent [2 0 R]"),
}
# A /Type /Page node that also has Kids (a real page below it).
child = b"<< /Type /Page /Parent 3 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"
files["leaf-page-with-kids"] = leaf(b"/Type /Page /Parent 2 0 R /Kids [6 0 R]", objs_extra=[child])
files["leaf-page-with-empty-kids"] = leaf(b"/Type /Page /Parent 2 0 R /Kids []")
files["leaf-page-with-bad-kids"] = leaf(b"/Type /Page /Parent 2 0 R /Kids 5")
# `-0` generations in references.
files["ref-minus-zero"] = build([b"<< /Type /Catalog /Pages 2 -0 R >>", b"<< /Type /Pages /Kids [3 -0 R] /Count 1 >>",
                                 b"<< /Type /Page /Parent 2 -0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 -0 R >> >> /Contents 4 -0 R >>",
                                 stream(content), font])
files["ref-plus-zero"] = build([b"<< /Type /Catalog /Pages 2 0 R >>", pages,
                                b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 +0 R >> >> /Contents 4 +0 R >>",
                                stream(content), font])
# Flate content damaged in the middle: what was inflated before the damage is kept.
long_text = b"".join(b"BT /F1 12 Tf 72 %d Td (Linea %d del texto) Tj ET\n" % (760 - 14 * i, i) for i in range(50))
z = bytearray(zlib.compress(long_text, 9))
z[len(z) // 2] ^= 0xFF
files["flate-damaged"] = leaf(b"/Type /Page /Parent 2 0 R", contents=stream(bytes(z), b"/Filter /FlateDecode"))
files["flate-truncated"] = leaf(b"/Type /Page /Parent 2 0 R", contents=stream(bytes(zlib.compress(long_text, 9))[: len(z) // 2], b"/Filter /FlateDecode"))
# Damaged /Encrypt entries.
files["encrypt-dangling"] = leaf(b"/Type /Page /Parent 2 0 R", trailer_extra="/Encrypt 99 0 R /ID [<00112233445566778899aabbccddeeff> <00112233445566778899aabbccddeeff>] ")
files["encrypt-null"] = leaf(b"/Type /Page /Parent 2 0 R", trailer_extra="/Encrypt null ")
files["encrypt-bogus-filter"] = leaf(b"/Type /Page /Parent 2 0 R", trailer_extra="/Encrypt << /Filter /Bogus /V 1 /R 2 /O <00> /U <00> /P -4 >> /ID [<00112233445566778899aabbccddeeff> <00112233445566778899aabbccddeeff>] ")
files["encrypt-int"] = leaf(b"/Type /Page /Parent 2 0 R", trailer_extra="/Encrypt 5 ")

os.makedirs(sys.argv[1], exist_ok=True)
for name, data in files.items():
    with open(os.path.join(sys.argv[1], "malformed-" + name + ".pdf"), "wb") as f:
        f.write(data)
print(len(files))
