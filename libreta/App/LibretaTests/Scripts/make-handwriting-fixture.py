#!/usr/bin/env python3
"""Writes Fixtures/handwriting-hershey.json: handwritten Spanish phrases for the «Escritura a texto» tests
(docs/SPEC.md "Escritura a texto", CA7), drawn with the single-stroke Hershey Script font plus natural jitter.

Each phrase is a list of stylus strokes in page points (y down) with pressure, tilt, azimuth and time, the way the
canvas stores them: the letters of a word are joined into one cursive stroke (as people write), accents, the dots
of the i and the bars of the t come afterwards as separate short strokes. The jitter is seeded, so the file is
deterministic: baseline wobble, per-letter scale and slant, position noise, sampling at 240 Hz at a writing
speed of about 110 pt/s, a pressure curve with ramps at both ends.

The font data comes from the Hershey fonts (see the notice written into the fixture and THIRD_PARTY_NOTICES.md),
as converted to SVG by Evil Mad Scientist in the npm package hersheytext 2.0.0:

    npm pack hersheytext@2.0.0 && tar xzf hersheytext-2.0.0.tgz
    python3 -I make-handwriting-fixture.py package/svg_fonts/HersheyScript1.svg ../Fixtures/handwriting-hershey.json

Usage: make-handwriting-fixture.py <HersheyScript1.svg> <out.json>
"""
import html
import json
import math
import random
import re
import sys

PHRASES = [
    # (text, seed, x-height in points, left, baseline of the first line)
    ("hola mundo", 11, 9.0, 72.0, 160.0),
    ("ecuación de segundo grado", 23, 8.0, 60.0, 260.0),
    ("mañana a las 10", 37, 9.5, 80.0, 360.0),
]

NOTICE = (
    "Handwriting fixtures generated from the Hershey Script 1-stroke font. The Hershey Fonts were originally "
    "created by Dr. A. V. Hershey while working at the U. S. National Bureau of Standards. The format of the Font "
    "data in this distribution was originally created by James Hurt, Cognition, Inc., 900 Technology Park Drive, "
    "Billerica, MA 01821 (mit-eddie!ci-dandelion!hurt). SVG conversion by Windell H. Oskay, "
    "www.evilmadscientist.com (npm hersheytext 2.0.0)."
)

UNITS_X_HEIGHT = 284.0   # x-height of the script glyphs in font units (the "o" is 284 high)
JOIN_GAP = 90.0          # font units: letters whose ends are this close are written in one stroke
SPEED = 110.0            # points per second
RATE = 240.0             # samples per second (Apple Pencil)


def load_glyphs(path):
    text = open(path, encoding="utf-8").read()
    glyphs = {}
    for m in re.finditer(r'<glyph unicode="([^"]*)"[^>]*?horiz-adv-x="([\d.]+)"(?:[^>]*?d="([^"]*)")?', text):
        ch = html.unescape(m.group(1))
        subpaths = []
        for part in re.split(r"(?=M )", m.group(3) or ""):
            nums = [float(v) for v in re.findall(r"-?[\d.]+", part)]
            pts = list(zip(nums[0::2], nums[1::2]))
            if len(pts) >= 2:
                subpaths.append(pts)
        glyphs[ch] = (float(m.group(2)), subpaths)
    return glyphs


def resample(poly, step):
    """Points every `step` along the polyline (keeps the corners)."""
    out = [poly[0]]
    for (x0, y0), (x1, y1) in zip(poly, poly[1:]):
        d = math.hypot(x1 - x0, y1 - y0)
        n = max(1, int(math.ceil(d / step)))
        for k in range(1, n + 1):
            out.append((x0 + (x1 - x0) * k / n, y0 + (y1 - y0) * k / n))
    return out


def phrase_strokes(glyphs, text, seed, x_height, left, baseline):
    rnd = random.Random(seed)
    scale = x_height / UNITS_X_HEIGHT
    words = text.split(" ")
    cursor = left
    main_strokes = []   # one list of polylines (points) per word: the cursive body
    extra_strokes = []  # accents, dots, bars
    for word in words:
        word_polys = []
        wobble_phase = rnd.uniform(0, math.tau)
        for ch in word:
            adv, subpaths = glyphs[ch]
            s = scale * rnd.uniform(0.96, 1.04)
            slant = rnd.uniform(-0.05, 0.08)
            dy = 0.6 * math.sin(wobble_phase + cursor / 35.0) + rnd.uniform(-0.3, 0.3)

            def tr(p):
                x, y = p
                return (cursor + (x + y * slant) * s, baseline + dy - y * s)

            for k, sp in enumerate(subpaths):
                poly = [tr(p) for p in sp]
                (word_polys if k == 0 else extra_strokes).append(poly)
            cursor += adv * s
        # Join the letters of the word when the pen would not lift.
        joined = []
        for poly in word_polys:
            if joined:
                (ex, ey), (sx, sy) = joined[-1][-1], poly[0]
                if math.hypot(sx - ex, sy - ey) <= JOIN_GAP * scale:
                    joined[-1] = joined[-1] + poly
                    continue
            joined.append(poly)
        main_strokes.extend(joined)
        cursor += glyphs[" "][0] * scale * rnd.uniform(0.9, 1.15)

    strokes = []
    t = 0.0
    for poly in main_strokes + extra_strokes:
        pts = resample(poly, SPEED / RATE)
        n = len(pts)
        tilt = rnd.uniform(38, 52)
        azimuth = rnd.uniform(200, 240)
        points = []
        for i, (x, y) in enumerate(pts):
            f = i / max(n - 1, 1)
            ramp = min(1.0, f / 0.12, (1 - f) / 0.15) if n > 6 else 1.0
            pressure = max(0.05, min(1.0, 0.25 + 0.45 * ramp + 0.08 * math.sin(i / 9.0) + rnd.uniform(-0.03, 0.03)))
            points.append([
                round(x + rnd.gauss(0, 0.12), 3),
                round(y + rnd.gauss(0, 0.12), 3),
                round(pressure, 3),
                round(tilt + rnd.uniform(-2, 2), 2),
                round(azimuth + rnd.uniform(-3, 3), 2),
                round(t + i * 1000.0 / RATE, 2),
            ])
        strokes.append({"points": points})
        t = points[-1][5] + rnd.uniform(120, 260)  # pen lifted
    return strokes


def main():
    glyphs = load_glyphs(sys.argv[1])
    phrases = []
    for text, seed, xh, left, baseline in PHRASES:
        phrases.append({
            "text": text,
            "xHeight": xh,
            "baseline": baseline,
            "left": left,
            "strokes": phrase_strokes(glyphs, text, seed, xh, left, baseline),
        })
    out = {
        "format": "libreta-handwriting-fixture",
        "version": 1,
        "notice": NOTICE,
        "point": ["x", "y", "pressure", "tilt", "azimuth", "time"],
        "phrases": phrases,
    }
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
        f.write("\n")


if __name__ == "__main__":
    main()
