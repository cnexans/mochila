"""Writes the render-budget and repeated-leaf PDFs of conformance/pdf/render_budget.json (review round 2).
Usage: python3 -I make-render-budget-pdfs.py conformance/pdf/files"""
import sys, os
out = sys.argv[1]
def pdf(objects, size=None, extra_free=0, trailer_size=True):
    b = bytearray(b"%PDF-1.4\n")
    offs = []
    for i, o in enumerate(objects):
        offs.append(len(b))
        b += f"{i+1} 0 obj\n".encode() + o.encode("latin-1") + b"\nendobj\n"
    x = len(b)
    n = len(objects) + 1 + extra_free
    b += f"xref\n0 {n}\n0000000000 65535 f \n".encode()
    for o in offs: b += f"{o:010d} 00000 n \n".encode()
    for _ in range(extra_free): b += b"0000000000 65535 f \n"
    sz = f"/Size {size or n} " if trailer_size else ""
    b += f"trailer\n<< {sz}/Root 1 0 R >>\nstartxref\n{x}\n%%EOF\n".encode()
    return bytes(b)
def page_pdf(content, forms=()):
    xo = " ".join(f"/F{i} {5+i} 0 R" for i in range(len(forms)))
    res = f"<< /XObject << {xo} >> >>"
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources {res} /Contents 4 0 R >>",
            f"<< /Length {len(content)} >>\nstream\n{content}\nendstream"]
    for f in forms: objs.append(f"<< /Type /XObject /Subtype /Form /BBox [0 0 10 10] /Resources {res} /Length {len(f)} >>\nstream\n{f}\nendstream")
    return pdf(objs)
files = {
    "render-simple.pdf": page_pdf("0 0 m 10 10 l S"),
    "render-50000.pdf": page_pdf("0 0 m " * 50000),
    "render-50001.pdf": page_pdf("0 0 m " * 50001),
    "render-free-ops.pdf": page_pdf("1 0 0 rg q Q BT /F1 12 Tf ET " * 20000 + "BI /W 1 /H 1 ID x EI"),
    "render-form-once.pdf": page_pdf("/F0 Do", ["0 0 m " * 30000]),
    "render-form-twice.pdf": page_pdf("/F0 Do /F0 Do", ["0 0 m " * 30000]),
    "render-form-self.pdf": page_pdf("/F0 Do", ["/F0 Do"]),
    "render-form-cycle.pdf": page_pdf("/F0 Do", ["/F1 Do", "/F0 Do"]),
}
def dup(count, repeats, extra_free=0, size=None, trailer_size=True):
    kids = " ".join(["3 0 R"] * repeats)
    return pdf(["<< /Type /Catalog /Pages 2 0 R >>", f"<< /Type /Pages /Kids [{kids}] /Count {count} >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>",
                "<< /Length 15 >>\nstream\n0 0 m 10 10 l S\nendstream"], size=size, extra_free=extra_free, trailer_size=trailer_size)
files.update({
    "malformed-dupleaf-3.pdf": dup(3, 3),
    "malformed-dupleaf-4.pdf": dup(4, 4),
    "malformed-dupleaf-5.pdf": dup(5, 5),
    "malformed-dupleaf-6.pdf": dup(6, 6),
    "malformed-dupleaf-free-6.pdf": dup(6, 6, extra_free=4),
    "malformed-dupleaf-free-7.pdf": dup(7, 7, extra_free=4),
    "malformed-dupleaf-free-8.pdf": dup(8, 8, extra_free=4),
    "malformed-dupleaf-free-9.pdf": dup(9, 9, extra_free=4),
    "malformed-dupleaf-size-8.pdf": dup(8, 8, size=12),
    "malformed-dupleaf-size-12.pdf": dup(12, 12, size=12),
    "malformed-dupleaf-size-11.pdf": dup(11, 11, size=12),
    "malformed-dupleaf-small-size-4.pdf": dup(4, 4, size=3),
    "malformed-dupleaf-small-size-5.pdf": dup(5, 5, size=3),
    "malformed-dupleaf-free-small-size-8.pdf": dup(8, 8, extra_free=4, size=3),
    "malformed-dupleaf-no-size-3.pdf": dup(3, 3, trailer_size=False),
    "malformed-dupleaf-fewer-kids.pdf": dup(5, 3, size=6),
    "malformed-dupleaf-free-10.pdf": dup(10, 10, extra_free=4),
})
def no_startxref(v):
    return v[:v.rfind(b"startxref")] + b"%%EOF\n"
files.update({
    "malformed-size-missing.pdf": dup(1, 1, trailer_size=False),
    "malformed-size-real.pdf": dup(1, 1).replace(b"/Size 5", b"/Size 5.0"),
    "malformed-size-zero.pdf": dup(1, 1, size=0),
    "malformed-size-missing-rebuilt.pdf": no_startxref(dup(1, 1, trailer_size=False)),
    "malformed-dupleaf-rebuilt-3.pdf": no_startxref(dup(3, 3, size=2)),
    "malformed-dupleaf-rebuilt-5.pdf": no_startxref(dup(5, 5, size=2)),
})
for k, v in files.items():
    open(os.path.join(out, k), "wb").write(v)
print(len(files))
