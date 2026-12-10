#!/usr/bin/env python3
"""Writes conformance/pdf/files/forms-*.pdf and text-gaps-*.pdf (review round 6).

forms-*: text inside Form XObjects, as scanned books keep their OCR layer (Acrobat Paper Capture: the page draws one
form that draws another, whose invisible text, `3 Tr`, uses a Type 0 Identity-H font with ToUnicode); which resources
a form reads (its own, else those of the content that draws it); forms drawn twice, image XObjects and unknown names;
cycles and nesting deeper than PDFBudget.maxResourceDepth; forms past the page's worst-case content budget.

text-gaps-*: whether text runs placed apart on one line are one word or two, by the fonts' advance widths (Quartz
draws ligatures and kerned runs as text objects of their own at absolute positions): simple fonts with /Widths,
Type 0 fonts with /W, Tc / Tw / Tz (saved by q, restored by Q), TJ adjustments, Td moves inside an object, the `"`
operator's spacings, rotated text and fonts without widths (the earlier rules).

The files are committed: run this only to see how they were made (it reproduces them byte for byte).

Usage: conformance/pdf/make-forms-text-pdfs.py conformance/pdf/files
"""
import os
import sys

out_dir = sys.argv[1]


def pdf(objs):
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


def stream(head, content):
    return head + b" /Length %d >>\nstream\n" % len(content) + content + b"\nendstream"


def write(name, objs):
    with open(os.path.join(out_dir, name + ".pdf"), "wb") as f:
        f.write(pdf(objs))


def page_objs(resources, content):
    """Objects 1–3: catalog, pages, page (object 4 = its content); the caller appends from object 5."""
    return [b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources " + resources + b" /Contents 4 0 R >>",
            stream(b"<<", content)]


# Identity-H: CIDs = 2-byte codes. The OCR font maps CID n to the character with code n + 29 (as Paper Capture's
# subset numbering: 0x0003 = space, 0x0024 = A …), widths 500 except space 250 and the ligature «fi» (CID 0x00C0).
def cid(ch):
    return 0x00C0 if ch == "fi" else ord(ch) - 29


def hexs(text):
    out = []
    i = 0
    while i < len(text):
        if text.startswith("fi", i):
            out.append(cid("fi")); i += 2
        else:
            out.append(cid(text[i])); i += 1
    return b"<" + b"".join(b"%04X" % c for c in out) + b">"


def to_unicode(chars):
    entries = []
    for ch in sorted(set(chars), key=cid):
        dst = ch.encode("utf-16-be").hex().upper().encode()
        entries.append(b"<%04X> <%s>" % (cid(ch), dst))
    body = (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n"
            b"1 begincodespacerange <0000> <FFFF> endcodespacerange\n"
            b"%d beginbfchar\n" % len(entries) + b"\n".join(entries) + b"\nendbfchar\nendcmap end end")
    return stream(b"<<", body)


OCR_TEXT = ["Las ecuaciones de Cauchy-Riemann ", "Una función analítica define ", "el flujo"]
ocr_chars = set("".join(OCR_TEXT).replace("fi", "")) | {"fi"}


def ocr_font(first):
    """Type 0 Identity-H font at objects first…first+2 (font, descendant, ToUnicode)."""
    w = b"[3 [250] 4 120 500 192 [500]]"  # space 250, CIDs 4–120 500, the ligature 500
    return [b"<< /Type /Font /Subtype /Type0 /BaseFont /HiddenHorzOCR /Encoding /Identity-H /DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>" % (first + 1, first + 2),
            b"<< /Type /Font /Subtype /CIDFontType2 /BaseFont /HiddenHorzOCR /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /DW 1000 /W " + w + b" >>",
            to_unicode(ocr_chars)]


def ocr_words(words, x, y, size=9.6):
    """One text object per word at an absolute Tm, invisible (3 Tr), each word ending in its space glyph."""
    out = b""
    for wd in words:
        out += b"BT\n/Suspect <</Conf 0 >>BDC\n/C2_0 1 Tf\n0.02 Tc 3 Tr %.4g 0 0 %.4g %.2f %.2f Tm\n%s Tj\nEMC\nET\n" % (size, size, x, y, hexs(wd + " "))
        x += size * 0.5 * (len(wd.replace("fi", "f")) + 1) + 4
    return out


# forms-ocr: page → /Fm0 (only XObjects) → /Fm0 of its own (the text, an image drawn first).
inner = b"0 TL\nq\nq\n439.44 0 0 609.6 0 0 cm\n/Im0 Do\nQ\n"
inner += ocr_words(["Las", "ecuaciones", "de", "Cauchy-Riemann"], 30.9, 558)
inner += ocr_words(["Una", "función", "analítica", "define"], 30.9, 534)
# A Td inside the object, on the same line: the word continues (its space glyph separates).
inner += b"BT\n/C2_0 1 Tf\n3 Tr 9.6 0 0 9.6 30.9 510 Tm\n%s Tj\n3.2 0 Td\n%s Tj\nET\n" % (hexs("el "), hexs("flujo"))
inner += b"Q\n"
objs = page_objs(b"<< /XObject << /Fm0 5 0 R >> >>", b"q 1 0 0 1 6.3865 4.1173 cm /Fm0 Do Q \n")
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [-6.006 0 433.434 609.6] /Matrix [1 0 0 1 0 0] /Resources << /XObject << /Fm0 6 0 R >> >>",
                   b"0 TL\nq\nq\n1 0 0 1 -6.006 0 cm\n/Fm0 Do\nQ\nQ\n"))
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 439.44 609.6] /Resources << /Font << /C2_0 8 0 R >> /XObject << /Im0 7 0 R >> >>", inner))
objs.append(stream(b"<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", b"\x80"))
objs += ocr_font(8)
write("forms-ocr", objs)

# forms-resources: the page's F1 maps «A» to «é» (/Differences); a form with resources of its own does not see it,
# one without /Resources uses the page's. Text before and after the forms, a form drawn twice, an image and a
# missing name.
content = b"BT /F1 12 Tf 72 700 Td (antes A) Tj ET\n"
content += b"/Own Do\n/Inherit Do\n/Img Do\n/Missing Do\n/Inherit Do\n"
content += b"BT /F1 12 Tf 72 600 Td (despu\xe9s A) Tj ET\n"
objs = page_objs(b"<< /Font << /F1 5 0 R >> /XObject << /Own 6 0 R /Inherit 7 0 R /Img 8 0 R >> >>", content)
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /BaseEncoding /WinAnsiEncoding /Differences [65 /eacute] >> >>")
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792] /Resources << /Font << /F2 9 0 R >> >>",
                   b"BT /F1 12 Tf 72 680 Td (propia A) Tj /F2 12 Tf 0 -14 Td (segunda A) Tj ET"))
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792]", b"BT /F1 12 Tf 72 640 Td (heredada A) Tj ET"))
objs.append(stream(b"<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8", b"\x80"))
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
write("forms-resources", objs)

# forms-nesting: A draws B, B draws A (a cycle) and itself; then a chain of ten forms, each saying its level (forms
# nest at most 8 deep: levels 9 and 10 are not read). Text after a form keeps its font (restored after the form).
names = [b"L%d" % i for i in range(1, 11)]
content = b"BT /F1 12 Tf 72 700 Td (inicio) Tj ET\n/A Do\n/L1 Do\nBT 72 100 Td (fin) Tj ET\n"
xo = b" ".join(b"/%s %d 0 R" % (n, 9 + i) for i, n in enumerate(names))
objs = page_objs(b"<< /Font << /F1 5 0 R >> /XObject << /A 6 0 R /B 7 0 R " + xo + b" >> >>", content)
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
res = b"/Resources << /Font << /F1 5 0 R /F9 8 0 R >> /XObject << /A 6 0 R /B 7 0 R " + xo + b" >> >>"
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792] " + res, b"BT /F1 12 Tf 72 680 Td (forma A) Tj ET /B Do"))
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792] " + res, b"BT /F9 12 Tf 72 660 Td (forma B) Tj ET /A Do /B Do"))
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Differences [65 /eacute] >> >>")
for i, n in enumerate(names):
    nxt = b"/%s Do" % names[i + 1] if i + 1 < len(names) else b""
    objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792] " + res,
                       b"BT /F1 12 Tf 72 %d Td (nivel %d) Tj ET %s" % (600 - 20 * i, i + 1, nxt)))
write("forms-nesting", objs)


def lzw_literal(data):
    """LZW (EarlyChange 1) that only writes literal codes, 9 bits each, clearing the table every 250 codes."""
    codes = [256]
    for i, b in enumerate(data):
        if i and i % 250 == 0:
            codes.append(256)
        codes.append(b)
    codes.append(257)
    bits = "".join(format(c, "09b") for c in codes)
    bits += "0" * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


# forms-budget: an LZW form whose worst case is 4096 × its length (≈ 140 MB) fits the page's 256 MiB once; drawn a
# second time it does not (the page's text keeps the first drawing and what follows).
filler = b"BT /F1 12 Tf 72 700 Td (grande) Tj ET\n" + b"% " + b"x" * 34000 + b"\n"
packed = lzw_literal(filler)
content = b"/Big Do\n/Big Do\n/Small Do\n"
objs = page_objs(b"<< /Font << /F1 5 0 R >> /XObject << /Big 6 0 R /Small 7 0 R >> >>", content)
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792] /Filter /LZWDecode", packed))
objs.append(stream(b"<< /Type /XObject /Subtype /Form /BBox [0 0 612 792]", b"BT /F1 12 Tf 72 600 Td (chica) Tj ET"))
write("forms-budget", objs)

# text-gaps-simple: a TrueType font with /Widths (every code 500/1000 em, space 250, «fl» 0xDF 550) and /MissingWidth.
# Runs as Quartz draws them (size 1 font, matrix scale 14): a ligature object where the word's last run ended joins
# it; one 0.3 em further is a new word.
widths = b"[" + b" ".join(b"250" if c == 32 else (b"550" if c == 0xDF else b"500") for c in range(32, 256)) + b"]"
gap_font = (b"<< /Type /Font /Subtype /TrueType /BaseFont /Helvetica /FirstChar 32 /LastChar 255 /Widths " + widths +
            b" /FontDescriptor 6 0 R /Encoding << /BaseEncoding /WinAnsiEncoding /Differences [223 /fl] >> >>")
c = b""
x = 72.0


def run(text, x, y=700.0, size=14.0, extra=b""):
    return b"BT %s %.4g 0 0 %.4g %.3f %.3f Tm /F1 1 Tf (%s) Tj ET\n" % (extra, size, size, x, y, text)


def adv(text, size=14.0):
    return sum(250 if ch == 32 else (550 if ch == 0xDF else 500) for ch in text) / 1000 * size


line = [b"Funci\xf3n anal\xedtica; el ", b"\xdf", b"ujo"]
for t in line:
    c += run(t, x)
    x += adv(t)
c += run(b"aparte", x + 0.3 * 14)            # 0.3 em after «flujo»: a new word
x = x + 0.3 * 14 + adv(b"aparte")
c += run(b"junto", x + 0.1 * 14)             # 0.1 em: the same word («apartejunto»)
x = x + 0.1 * 14 + adv(b"junto")
c += run(b"atr\xe1s", x - 0.8 * 14)          # 0.8 em back (overprinted): apart
# Tc, Tw and Tz move the pen: «des» with Tc 0.1 and Tz 50, then «pacio» where those spacings put it.
x = 72.0
c += b"q 0.1 Tc 50 Tz\n" + run(b"des", x, 680)
x += (adv(b"des", 1) * 14 + 3 * 0.1) * 0.5
c += run(b"pacio", x, 680) + b"Q\n"
# After Q the spacings are 0 again: «otra» placed by plain widths joins «palabra».
x = 72.0
c += run(b"otra", x, 660) + run(b"palabra", x + adv(b"otra"), 660)
# Tw only widens code 32: «a b» with Tw 2 (text space) ends 2 × 14 further.
x = 72.0
c += b"BT 2 Tw 14 0 0 14 72 640 Tm /F1 1 Tf (a b) Tj ET\n"
c += run(b"c", x + adv(b"a b") + 2 * 14, 640) + b"BT 0 Tw ET\n"
# TJ adjustments move the pen: «[(ka) -500 (yak)]» then «ismo» right after → «ka yakismo» (−500 is no space).
x = 72.0
c += b"BT 14 0 0 14 72 620 Tm /F1 1 Tf [(ka) -500 (yak)] TJ ET\n"
c += run(b"ismo", x + adv(b"kayak") + 0.5 * 14, 620)
# Inside one object: a Td that skips a word gap is a space, one that does not is not.
c += b"BT /F1 12 Tf 72 600 Td (uno) Tj 22 0 Td (dos) Tj 22 0 Td (tres) Tj ET\n"
# The " operator sets Tw and Tc before showing.
c += b"BT /F1 12 Tf 14 TL 72 580 Td 0 0 (cuatro) \" ET\n"
# Rotated text (b ≠ 0): positions unknown, the earlier rule (a new object on the line is a new word).
c += b"BT 0 1 -1 0 300 400 Tm /F1 12 Tf (gi) Tj ET BT 0 1 -1 0 300 412 Tm /F1 12 Tf (ro) Tj ET\n"
objs = page_objs(b"<< /Font << /F1 5 0 R /F2 7 0 R >> >>", c +
                 b"BT /F2 1 Tf 14 0 0 14 72 520 Tm (sin) Tj ET BT /F2 1 Tf 14 0 0 14 93 520 Tm (anchos) Tj ET\n")
objs.append(gap_font)
objs.append(b"<< /Type /FontDescriptor /FontName /Helvetica /Flags 32 /MissingWidth 400 >>")
objs.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
write("text-gaps-simple", objs)

# text-gaps-cid: the OCR font (Type 0, /W) on a visible page: «de» + «fi» + «nición» as three objects that touch
# (one word), then «Cauchy-» and «Riemann» 0.2 em apart (two). A Type 0 font with another CMap has no widths.
c = b""
x = 72.0


def cid_adv(text, size):
    total = 0
    i = 0
    while i < len(text):
        if text.startswith("fi", i):
            total += 500; i += 2
        else:
            total += 250 if text[i] == " " else 500; i += 1
    return total / 1000 * size


for t in ["de", "fi", "nición"]:
    c += b"BT /C2_0 1 Tf 12 0 0 12 %.3f 700 Tm %s Tj ET\n" % (x, hexs(t))
    x += cid_adv(t, 12)
x = 72.0
c += b"BT /C2_0 1 Tf 12 0 0 12 %.3f 680 Tm %s Tj ET\n" % (x, hexs("Cauchy-"))
x += cid_adv("Cauchy-", 12) + 0.2 * 12
c += b"BT /C2_0 1 Tf 12 0 0 12 %.3f 680 Tm %s Tj ET\n" % (x, hexs("Riemann"))
objs = page_objs(b"<< /Font << /C2_0 5 0 R >> >>", c)
objs += ocr_font(5)
write("text-gaps-cid", objs)
