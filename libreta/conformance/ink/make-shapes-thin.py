#!/usr/bin/env python3
"""Writes conformance/ink/shapes_thin.json (review round 5): closed strokes that are thin — a line drawn and retraced —
are fitted as a line from the first sample to the farthest one, never as a squashed ellipse or polygon; thin but real
ellipses and rectangles keep their kind. Deterministic (seeded jitter, quantized like stored strokes); the file is
committed: run this only to see how it was made.

Usage: conformance/ink/make-shapes-thin.py > conformance/ink/shapes_thin.json
"""
import json, math


def lcg(seed):
    s = seed
    def rnd():
        nonlocal s
        s = (s * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        return (s >> 11) / float(1 << 53) - 0.5
    return rnd


def q(v): return round(v * 20) / 20


def finish(path, seed, jitter=0.3):
    rnd = lcg(seed)
    out = []
    for i, (x, y) in enumerate(path):
        p = 0.35 + 0.25 * math.sin(i / 9.0)
        out.append([q(x + rnd() * jitter * 2), q(y + rnd() * jitter * 2), round(p * 255) / 255, 0, 0, i * 8])
    return out


def seg(a, b, n):
    return [(a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n) for k in range(n)]


def retrace(a, b, offset, n=25):
    """From a to b, then back along a parallel line `offset` points away (normal to the segment)."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    l = math.hypot(dx, dy)
    nx, ny = -dy / l * offset, dx / l * offset
    return seg(a, b, n) + seg(b, a, n) + [a] if offset == 0 else \
        seg(a, b, n) + seg((b[0] + nx, b[1] + ny), (a[0] + nx, a[1] + ny), n) + [(a[0] + nx, a[1] + ny)]


def ellipse(cx, cy, rx, ry, n=72):
    return [(cx + rx * math.cos(k * 2 * math.pi / n), cy + ry * math.sin(k * 2 * math.pi / n)) for k in range(n + 1)]


def rect(x, y, w, h):
    cs = [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
    path = []
    for j in range(4):
        a, b = cs[j], cs[(j + 1) % 4]
        path += seg(a, b, max(1, int(math.hypot(b[0] - a[0], b[1] - a[1]) / 2)))
    return path + [cs[0]]


cases = []
def c(name, expect, pts): cases.append({"name": name, "fn": "shape.fit", "in": {"expect": expect, "points": pts}})

# The review's repro: 51 samples from (100,100) to (300,100), back along y≈102 (exact, no jitter).
repro = [(100 + 200 * k / 25, 100) for k in range(26)] + [(300 - 200 * k / 25, 102) for k in range(1, 26)]
c("retraced-line-review", "line", [[x, y, 0.5, 0, 0, i * 8] for i, (x, y) in enumerate(repro)])
c("retraced-line-2pt", "line", finish(retrace((100, 200), (320, 200), 2), 1))
c("retraced-line-4pt", "line", finish(retrace((100, 260), (320, 263), 4), 2))
c("retraced-line-diagonal", "line", finish(retrace((100, 300), (260, 460), 3), 3))
c("retraced-line-vertical", "line", finish(retrace((400, 100), (402, 330), 2.5), 4))
c("retraced-line-long-8pt", "line", finish(retrace((60, 600), (540, 610), 8, n=60), 5))
c("retraced-zigzag", None, finish(seg((100, 700), (200, 700), 12) + seg((200, 700), (150, 703), 6) + seg((150, 703), (300, 700), 18) + seg((300, 700), (100, 702), 24) + [(100, 702)], 6))
c("thin-ellipse-rx100-ry10", "ellipse", finish(ellipse(300, 400, 100, 10), 7))
c("thin-rectangle-200x10", "rectangle", finish(rect(100, 500, 200, 10), 8))
c("flat-ellipse-rx120-ry6", "ellipse", finish(ellipse(300, 760, 120, 6), 9, jitter=0.1))

DESCRIPTION = ("Review round 5: a closed stroke thinner than max(5 pt, 4 % of its length) across its principal axis is a "
               "line drawn and retraced: shape.fit gives a line from the first sample to the farthest one (or nothing), "
               "never a squashed ellipse; thin real ellipses and rectangles keep their kind. Written by make-shapes-thin.py.")
print(json.dumps({"description": DESCRIPTION, "cases": cases}, ensure_ascii=False, indent=1))
