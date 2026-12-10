#!/usr/bin/env python3
"""Writes conformance/pdf/files/malformed-gen-*, malformed-xref-*, malformed-box-* and content-stack-*.pdf: the review-
round-4 probes of CoreGraphics (2026-12-10) behind the PdfReader changes — generations of references and cross-reference
entries, damaged cross-reference entries, repeated keys, crop and media boxes, and the content stream's operand stack.
The expected outcomes are recorded from LibretaCore (which asks CoreGraphics). The files are committed: run this only to
see how they were made (it reproduces them byte for byte). The `malformed-fuzz-m*.pdf` files are mutants of the other
fixtures from the review's differential fuzzing, copied as they were; `mutants.json` holds the seeded mutation fuzz.

Usage: conformance/pdf/make-malformed-round4-pdfs.py conformance/pdf/files
"""
import os
import sys

out_dir = sys.argv[1]
boxes = open(os.path.join(out_dir, "boxes.pdf"), "rb").read()
xref_at = boxes.index(b"xref\n")


def entry(n):
    return xref_at + len(b"xref\n0 19\n") + 20 * n


def with_gen(data, n, gen):
    p = entry(n) + 11
    return data[:p] + b"%05d" % gen + data[p + 5:]


def write(name, data):
    with open(os.path.join(out_dir, name + ".pdf"), "wb") as f:
        f.write(data)


# Generations: a reference must name its cross-reference entry's generation (unless the object was read already); the
# generation in the object's own header is not looked at.
write("malformed-gen-catalog-entry", with_gen(boxes, 1, 1))
write("malformed-gen-content-entry", with_gen(boxes, 4, 1))
write("malformed-gen-page-entry", with_gen(boxes, 5, 1))
write("malformed-gen-font-entry", with_gen(boxes, 3, 1))
write("malformed-gen-root-ref", boxes.replace(b"/Root 1 0 R", b"/Root 1 1 R"))
write("malformed-gen-content-header", boxes.replace(b"\n4 0 obj", b"\n4 1 obj"))
write("malformed-gen-content-header-entry", with_gen(boxes.replace(b"\n4 0 obj", b"\n4 1 obj"), 4, 1))
write("malformed-gen-content-all", with_gen(boxes.replace(b"\n4 0 obj", b"\n4 1 obj").replace(b"/Contents 4 0 R", b"/Contents 4 1 R"), 4, 1))
write("malformed-gen-content-ref", boxes.replace(b"/Contents 4 0 R", b"/Contents 4 1 R"))
write("malformed-gen-kid-ref", boxes.replace(b"/Kids [5 0 R", b"/Kids [5 1 R"))
i = boxes.index(b"/Parent 2 0 R")
write("malformed-gen-parent-read", boxes[:i] + b"/Parent 2 1 R" + boxes[i + 13:])
write("malformed-gen-parent-unread", boxes[:i] + b"/Parent 3 1 R" + boxes[i + 13:])

# Cross-reference entries: generation 0…65535 and `n`/`f`, or the table is rebuilt; the header's object number is not
# checked; a repeated dictionary key: the last one counts.
write("malformed-xref-gen-65535", with_gen(boxes, 4, 65535))
write("malformed-xref-gen-65536", with_gen(boxes, 4, 65536))
write("malformed-xref-type-x", boxes[:entry(4) + 17] + b"x" + boxes[entry(4) + 18:])
write("malformed-xref-header-number", boxes.replace(b"\n9 0 obj", b"\n5 0 obj"))
write("malformed-xref-dup-key", boxes.replace(b"/Type /Font /Subtype /Type1 /BaseFont /Helvetica",
                                              b"/Type /Font /Subtype /Type1 /BaseFont /Courier /BaseFont /Helvetica"))

# Boxes: the crop box is not clipped to the media box; a box that is not four numbers is skipped (inherited).
o = b"/MediaBox [0 0 612 1008] /CropBox [36 36 576 756]"
def box(new): return boxes.replace(o, new.ljust(len(o)))
write("malformed-box-no-media", box(b"/CropBox [36 36 576 756]"))
write("malformed-box-crop-beyond-media", box(b"/MediaBox [99 99 300 300] /CropBox [6 6 576 756]"))
write("malformed-box-crop-outside-media", box(b"/MediaBox [0 0 30 30] /CropBox [400 400 576 756]"))
write("malformed-box-five-numbers", boxes.replace(b"/MediaBox [0 0 612 792]", b"/MediaBox [0 0 612 7 2]"))


def page(content):
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F 4 0 R >> >> /Contents 5 0 R >>",
            b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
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


# The content stream's operand stack (CGPDFScanner): leftovers carry over; a failed number pop leaves the object, a
# failed string/array pop takes it; an operator inside an array drops it up to the next `]` (all of the rest without one).
stack = {
    "leftover-tm": b"BT /F 12 Tf 1 0 0 1 72 (x) Tj 700 Tm (y) Tj ET",
    "unknown-op": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj 1 0 0 1 72 650 foo Tm (y) Tj ET",
    "stray-paren": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj 1 0 0 1 72 ) 650 Tm (y) Tj ET",
    "across-et": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj 1 0 0 1 72 ET BT 650 Tm (y) Tj ET",
    "td-leftover": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj 0 (z) Tj -20 Td (y) Tj ET",
    "tj-nonstring": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) 5 Tj 1 0 0 1 72 650 Tm (y) Tj ET",
    "failed-number-pop": b"BT /F 12 Tf 1 0 0 1 72 650 1 0 0 1 72 700 (s) Tm (x) Tj Tm (y) Tj ET",
    "failed-string-pop": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (y) (x) 5 Tj Tj ET",
    "failed-array-pop": b"BT /F 12 Tf 1 0 0 1 72 700 Tm [(y)] (x) TJ TJ ET",
    "td-failed-pop": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj -30 (s) Td (y) Tj Td (z) Tj ET",
    "op-in-open-array": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj [0 0 5 Tf 1 0 0 1 72 650 Tm (y) Tj ET",
    "op-in-closed-array": b"BT /F 12 Tf 1 0 0 1 72 700 Tm (x) Tj [0 foo 1] pop 1 0 0 1 72 650 Tm (y) Tj ET",
    "op-in-tj-array": b"BT /F 12 Tf 1 0 0 1 72 700 Tm [(Mec) foo) -300 (x)] TJ 1 0 0 1 72 650 Tm (y) Tj ET",
    "hex-cut": b"BT /F 12 Tf 1 0 0 1 72 700 Tm <78 700 Td (y) Tj ET",
}
for name, content in stack.items():
    write("content-stack-" + name, page(content))
