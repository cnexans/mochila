#!/usr/bin/env python3
"""Writes conformance/ink/budget.json (review round 4): strokes past the outline render budget
(`InkGeometry.outlineCostBudget`) and real-looking ones that stay within it. Run once; the output is committed.
Points are on the stroke blob's grid (1/20 pt; pressure, tilt and azimuth as stored), so both cores read them as-is."""
import json, math, os

def q(v, step):
    return round(round(v / step) * step, 4)

def scribble(n, s, a=0.37, b=0.481, cx=300, cy=400, tilt=(50, 80), roll=False):
    pts = []
    for i in range(n):
        x = cx + s * math.sin(a * i)
        y = cy + s * math.cos(b * i)
        p = 0.5 + 0.4 * math.sin(i * 0.1)
        t = tilt[0] + (tilt[1] - tilt[0]) * ((i * 7) % 31) / 30
        az = (i * 37) % 360 if roll else 0
        pts.append([q(x, 0.05), q(y, 0.05), round(round(p * 255) / 255, 4), round(round(t / 90 * 255) / 255 * 90, 4),
                    round(round(az / 360 * 256) % 256 / 256 * 360, 4), i * 4])
    return pts

def hatching(n, step=1.5, height=100, cx=100, cy=100):
    pts, y, d, x = [], 0.0, 1, 0.0
    for i in range(n):
        pts.append([q(cx + x, 0.05), q(cy + y, 0.05), 0.6, 30, 0, i * 4])
        y += d * step
        if y > height or y < 0:
            d = -d
            x += 2
    return pts

def wave(n):
    return [[q(50 + i * 0.4, 0.05), q(300 + 12 * math.sin(i * 0.05), 0.05), 0.5, 0, 0, i * 4] for i in range(n)]

def style(tool, width, color="#1C1C1EFF"):
    return {"tool": tool, "color": color, "width": width}

cases = [
    {"name": "pencil-scribble-2000", "fn": "ink.budget", "in": {"style": style("pencil", 24, "#4A4A4AFF"), "points": scribble(2000, 150)}},
    {"name": "ballpoint-dense-scribble", "fn": "ink.budget", "in": {"style": style("ballpoint", 8), "points": scribble(2000, 10)}},
    {"name": "ballpoint-scribble-6000", "fn": "ink.budget", "in": {"style": style("ballpoint", 24), "points": scribble(6000, 150)}},
    {"name": "highlighter-roll-scribble", "fn": "ink.budget", "in": {"style": style("highlighter", 18, "#F4C84259"), "points": scribble(3000, 60, roll=True)}},
    {"name": "pencil-hatching-real", "fn": "ink.budget", "in": {"style": style("pencil", 6, "#4A4A4AFF"), "points": hatching(2400)}},
    {"name": "fountain-long-line-real", "fn": "ink.budget", "in": {"style": style("fountain", 1.4), "points": wave(3000)}},
    {"name": "ballpoint-small-scribble-outline", "fn": "ink.outline", "in": {"style": style("ballpoint", 8), "points": scribble(600, 10)}},
]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "budget.json")
with open(out, "w", encoding="utf-8") as f:
    f.write('{\n  "description": "Outline render budget (review round 4, InkGeometry.outlineCostBudget): ink.budget {style, points} -> '
            'step (1 = whole stroke, else every k-th sample), command counts and costs; real writing stays at step 1. '
            'Written by make-budget.py.",\n  "cases": [\n')
    f.write(",\n".join("    " + json.dumps(c, separators=(", ", ": ")) for c in cases))
    f.write("\n  ]\n}\n")
print(out)
