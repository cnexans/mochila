import json, sys, math
out_path = sys.argv[1]
cases = []
def c(name, fn, inp): cases.append({"name": name, "fn": fn, "in": inp})

def paper(template="blank", color="white", size="a4", orientation="portrait", margin=False):
    w, h = {"a4": (595.28, 841.89), "letter": (612, 792), "a5": (419.53, 595.28), "legal": (612, 1008)}[size]
    if orientation == "landscape": w, h = h, w
    return {"template": template, "color": color, "size": size, "orientation": orientation, "margin": margin, "width": w, "height": h}

def stroke(id, pts, tool="ballpoint", color="#1C1C1EFF", width=1.4):
    return {"id": id, "kind": "stroke", "data": {"tool": tool, "color": color, "width": width}, "points": pts}

def zigzag(x, y, w, h, passes=6, steps=10):
    corners = [[x if k % 2 == 0 else x + w, y + h * k / passes] for k in range(passes + 1)]
    pts = []
    for i in range(1, len(corners)):
        a, b = corners[i-1], corners[i]
        for s in range(steps):
            t = s / steps
            pts.append([round(a[0] + (b[0]-a[0])*t, 3), round(a[1] + (b[1]-a[1])*t, 3), 0.5, 0, 0, (i-1)*40 + 40*t])
    pts.append([corners[-1][0], corners[-1][1], 0.5, 0, 0, passes*40])
    return pts

def line(x0, y0, x1, y1, n=20):
    return [[round(x0 + (x1-x0)*k/n, 3), round(y0 + (y1-y0)*k/n, 3), 0.5, 0, 0, k*8] for k in range(n+1)]

# Grouping
for i, t in enumerate(["hola mundo", "ecuación de segundo grado", "mañana a las 10"]):
    c(f"lines: «{t}» alone", "handwriting.lines", {"phrases": [{"phrase": i}]})
c("lines: two phrases, the lower written first", "handwriting.lines", {"phrases": [{"phrase": 1, "dy": -40, "prefix": "e"}, {"phrase": 0, "prefix": "h"}]})
c("lines: three phrases, close together", "handwriting.lines", {"phrases": [{"phrase": 2, "dy": -160, "prefix": "m"}, {"phrase": 0, "prefix": "h"}, {"phrase": 1, "dy": -70, "prefix": "e"}]})
c("lines: two phrases side by side on one line", "handwriting.lines", {"phrases": [{"phrase": 0, "prefix": "a"}, {"phrase": 0, "dx": 150, "prefix": "b"}]})
c("lines: highlighter, text and images are not handwriting", "handwriting.lines", {
    "phrases": [{"phrase": 0, "tool": "highlighter", "prefix": "hl"}],
    "elements": [{"id": "tx", "kind": "text", "data": {"frame": {"x": 70, "y": 140, "w": 100, "h": 20}, "markdown": "hola"}}]})
c("lines: pencil, fountain and marker are handwriting", "handwriting.lines", {"phrases": [{"phrase": 0, "tool": "pencil", "prefix": "pc"}, {"phrase": 0, "dy": 40, "tool": "fountain", "prefix": "fn"}, {"phrase": 0, "dy": 80, "tool": "marker", "prefix": "mk"}]})
c("lines: nothing", "handwriting.lines", {"elements": []})
c("lines: only dots (no bodies)", "handwriting.lines", {"elements": [stroke("d1", [[10, 10, 0.5], [10.4, 10.3, 0.5]]), stroke("d2", [[30, 11, 0.5], [30.5, 11.2, 0.5]])]})
c("lines: accent and dot marks join the word below them", "handwriting.lines", {"elements": [
    stroke("w1", zigzag(100, 192, 40, 8, passes=12)), stroke("w2", zigzag(144, 192, 30, 8, passes=10)),
    stroke("w3", zigzag(100, 232, 60, 8, passes=14)),
    stroke("acc", line(120, 186, 123, 183, 3)), stroke("dot", [[160, 186, 0.5], [160.5, 186.4, 0.5]]),
    stroke("bar", line(140, 228, 146, 228, 3))]})
c("lines: equal middles order by id", "handwriting.lines", {"elements": [stroke("zz", line(10, 50, 40, 50)), stroke("aa", line(10, 50, 40, 50))]})
# Block capitals with straight bars (review round 5): the bars of T, L, E, F, H stay on their letter's line (they were
# lines of their own: «TL» became «-», «11», «-»), as do a hyphen and an equals sign; a lone rule far below does not.
def caps(prefix, x, y, h, letters):
    out, k = [], 0
    for ch in letters:
        w = 0.5 * h
        segs = {"T": [(x, y, x + w, y), (x + w / 2, y, x + w / 2, y + h)],
                "L": [(x, y, x, y + h), (x, y + h, x + w * 0.8, y + h)],
                "H": [(x, y, x, y + h), (x + w, y, x + w, y + h), (x, y + h / 2, x + w, y + h / 2)],
                "I": [(x + w / 2, y, x + w / 2, y + h)],
                "E": [(x, y, x, y + h), (x, y, x + w, y), (x, y + h / 2, x + w * 0.8, y + h / 2), (x, y + h, x + w, y + h)],
                "F": [(x, y, x, y + h), (x, y, x + w, y), (x, y + h / 2, x + w * 0.8, y + h / 2)],
                "1": [(x + w / 2, y, x + w / 2, y + h)],
                "=": [(x, y + h * 0.4, x + w, y + h * 0.4), (x, y + h * 0.6, x + w, y + h * 0.6)],
                "-": [(x, y + h / 2, x + w * 0.6, y + h / 2)],
                "0": [], " ": []}[ch]
        if ch == "0":
            out.append(stroke(f"{prefix}{k:02d}", [[round(x + w / 2 + w / 2 * math.sin(a / 24 * 2 * math.pi), 3),
                                                   round(y + h / 2 - h / 2 * math.cos(a / 24 * 2 * math.pi), 3), 0.5, 0, 0, a * 8]
                                                  for a in range(25)]))
            k += 1
        for (x0, y0, x1, y1) in segs:
            out.append(stroke(f"{prefix}{k:02d}", line(x0, y0, x1, y1)))
            k += 1
        x += w + 0.3 * h
    return out
for name, letters, h in [("T", "T", 120), ("L", "L", 120), ("TL", "TL", 120), ("TL small", "TL", 30), ("LT", "LT", 120),
                         ("HI", "HI", 120), ("EF", "EF", 120), ("1 = 1", "1 = 1", 40), ("10 - 11", "10 - 11", 40)]:
    c(f"lines: block capitals «{name}»", "handwriting.lines", {"elements": caps("c", 100, 100, h, letters)})
c("lines: «TL» and a lone rule far below stay two lines", "handwriting.lines", {"elements": caps("c", 100, 100, 60, "TL") + [stroke("rule", line(100, 400, 300, 400))]})
c("lines: «TL» written as one line under «HI»", "handwriting.lines", {"elements": caps("h", 100, 100, 60, "HI") + caps("t", 100, 200, 60, "TL")})
c("placement: block capitals «TL» on ruled paper", "handwriting.placement", {"elements": caps("c", 100, 100, 30, "TL"), "paper": paper("ruled-medium")})

# Metrics
c("metrics: empty", "handwriting.metrics", {"points": []})
c("metrics: one point", "handwriting.metrics", {"points": [[5, 7, 0.5]]})
c("metrics: short ink (≤ 3 pt tall)", "handwriting.metrics", {"points": line(0, 10, 30, 12)})
c("metrics: a zigzag band 6 pt tall", "handwriting.metrics", {"points": zigzag(0, 100, 40, 6, passes=10)})
c("metrics: huge ink stays bounded", "handwriting.metrics", {"points": [[0, 0, 0.5], [900000, 900000, 0.5], [0, 900000, 0.5], [900000, 0, 0.5]]})

# Placement
pa_blank, pa_ruled = paper(), paper("ruled-medium")
for i in range(3):
    c(f"placement: phrase {i} on blank paper", "handwriting.placement", {"phrases": [{"phrase": i}], "paper": pa_blank})
    c(f"placement: phrase {i} on ruled paper", "handwriting.placement", {"phrases": [{"phrase": i}], "paper": pa_ruled})
c("placement: two lines (median x-height, leftmost edge, first baseline)", "handwriting.placement", {"phrases": [{"phrase": 0, "prefix": "h"}, {"phrase": 1, "dy": -40, "prefix": "e"}], "paper": paper("ruled-narrow", "yellow")})
c("placement: no lines", "handwriting.placement", {"elements": [], "paper": pa_blank})
c("placement: no lines, fallback to the ink", "handwriting.placement", {"elements": [], "paper": pa_blank, "inkBounds": {"x": 12, "y": 30, "w": 40, "h": 10}})
c("fontSize: steps", "handwriting.fontSize", {"xHeights": [0, 1, 5, 5.83, 5.835, 6.5, 7.42, 8, 9, 9.5, 12, 15, 20, 25, 40, 1000]})
c("snappedBaseline: ruled-medium A4", "handwriting.snappedBaseline", {"paper": pa_ruled, "baselines": [10, 60, 70.86, 73, 80, 85.6, 400, 403.1, 790, 800, 830, 841]})
c("snappedBaseline: ruled-wide landscape A5", "handwriting.snappedBaseline", {"paper": paper("ruled-wide", "black", "a5", "landscape"), "baselines": [0, 71, 100, 200, 300, 419]})
c("snappedBaseline: grid is not ruled", "handwriting.snappedBaseline", {"paper": paper("grid-5"), "baselines": [73, 100.3]})
c("snappedBaseline: cornell is not ruled", "handwriting.snappedBaseline", {"paper": paper("cornell"), "baselines": [73, 100.3]})
c("convertedText: white paper", "handwriting.convertedText", {"text": "hola *mundo* #1", "placement": {"x": 72, "baseline": 160, "size": 17}, "paper": pa_blank})
c("convertedText: black paper uses its ink", "handwriting.convertedText", {"text": "mañana a las 10", "placement": {"x": 80, "baseline": 360, "size": 20}, "paper": paper("dots", "black")})
tf = {"placement": {"x": 72, "baseline": 160, "size": 17}, "inkBounds": {"x": 70, "y": 140, "w": 90, "h": 26}, "paper": pa_blank, "textWidth": 70, "firstBaselineOffset": 15.2}
c("textFrame: replace", "handwriting.textFrame", dict(tf, keepInk=False))
c("textFrame: keep ink, under it", "handwriting.textFrame", dict(tf, keepInk=True))
c("textFrame: wide text is kept on the page", "handwriting.textFrame", dict(tf, textWidth=900))
c("textFrame: ink wider than text", "handwriting.textFrame", dict(tf, textWidth=10, inkBounds={"x": 70, "y": 140, "w": 300, "h": 26}))
c("textFrame: near the right edge", "handwriting.textFrame", dict(tf, placement={"x": 580, "baseline": 160, "size": 17}))
c("textFrame: left of the page", "handwriting.textFrame", dict(tf, placement={"x": -20, "baseline": 160, "size": 17}))
c("textFrame: above the page", "handwriting.textFrame", dict(tf, placement={"x": 72, "baseline": 5, "size": 17}))
c("textFrame: below the page", "handwriting.textFrame", dict(tf, placement={"x": 72, "baseline": 900, "size": 48}, keepInk=True, inkBounds={"x": 70, "y": 820, "w": 90, "h": 20}))

# Pen moves
c("startsNewRegion: around a line", "handwriting.startsNewRegion", {"pending": {"x": 72, "y": 145, "w": 140, "h": 22}, "baseline": 160, "xHeight": 9,
  "points": [[190, 157], [220, 150], [72, 174], [72, 175], [100, 122.4], [100, 121], [356, 150], [357, 150], [0.1, 150], [-1, 150]]})
c("startsNewRegion: tiny x-height counts as 2", "handwriting.startsNewRegion", {"pending": {"x": 0, "y": 0, "w": 100, "h": 20}, "baseline": 16, "xHeight": 0.5, "points": [[50, 19.2], [50, 19.3], [400, 10], [116, 10], [117, 10]]})
for i in range(3):
    c(f"writePhrase: phrase {i} stays one region", "handwriting.writePhrase", {"phrases": [{"phrase": i}]})
c("writePhrase: a second line starts a new region", "handwriting.writePhrase", {"phrases": [{"phrase": 0, "prefix": "a"}, {"phrase": 0, "dy": 40, "prefix": "b"}]})

# Gestures
c("gesture: every Hershey stroke is writing, not a scratch-out", "handwriting.gesture", {"phrases": [{"phrase": 0}, {"phrase": 1}, {"phrase": 2}]})
c("gesture: zigzag scratch-out", "handwriting.gesture", {"points": zigzag(10, 10, 40, 12)})
c("gesture: three passes are not enough", "handwriting.gesture", {"points": zigzag(10, 10, 40, 12, passes=3)})
c("gesture: a tall zigzag is not a scratch-out", "handwriting.gesture", {"points": zigzag(10, 10, 20, 30)})
c("gesture: narrow zigzag (< 8 pt)", "handwriting.gesture", {"points": zigzag(10, 10, 7, 4)})
c("gesture: straight line", "handwriting.gesture", {"points": [[k * 4, 10] for k in range(21)]})
c("gesture: vertical bar", "handwriting.gesture", {"points": [[50, 10 + k] for k in range(21)]})
c("gesture: slanted bar", "handwriting.gesture", {"points": line(50, 10, 54, 30)})
c("gesture: short bar (< 8 pt)", "handwriting.gesture", {"points": line(50, 10, 50, 17, 7)})
c("gesture: three points", "handwriting.gesture", {"points": [[0, 0], [10, 0], [0, 0]]})
c("reversalSpans: swings", "handwriting.reversalSpans", {"values": [0, 10, 9, 20, 0, 0.5, 1, 30, 29, 28.6, 31], "hysteresis": 1.5})
c("reversalSpans: empty and flat", "handwriting.reversalSpans", {"values": [3, 3.5, 2.6], "hysteresis": 1.5})
c("reversalSpans: none", "handwriting.reversalSpans", {"values": [], "hysteresis": 1})

g = {"advance": 6, "height": 12}
c("scratchingOut: the middle word", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 24, "y": 2, "w": 18, "h": 8}})
c("scratchingOut: the last word takes the space before", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 50, "y": 2, "w": 30, "h": 8}})
c("scratchingOut: the first word", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 0, "y": 2, "w": 14, "h": 8}})
c("scratchingOut: half a word is not enough", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 24, "y": 2, "w": 8, "h": 8}})
c("scratchingOut: two words", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 0, "y": 2, "w": 44, "h": 8}})
c("scratchingOut: outside", "handwriting.scratchingOut", {"text": "uno dos tres", "grid": g, "scratch": {"x": 200, "y": 2, "w": 18, "h": 8}})
c("scratchingOut: other line", "handwriting.scratchingOut", {"text": "uno dos\ntres cuatro", "grid": g, "scratch": {"x": 0, "y": 14, "w": 26, "h": 8}})
c("scratchingOut: accents and ñ", "handwriting.scratchingOut", {"text": "mañana sí", "grid": g, "scratch": {"x": -2, "y": 2, "w": 40, "h": 8}})
c("scratchingOut: explicit boxes", "handwriting.scratchingOut", {"text": "ab cd", "scratch": {"x": 20, "y": 0, "w": 20, "h": 10},
  "boxes": [[0, 1, 0, 0, 8, 10, False], [1, 2, 8, 0, 8, 10, False], [2, 3, 16, 0, 4, 10, True], [3, 4, 20, 0, 8, 10, False], [4, 5, 28, 0, 8, 10, False]]})
c("scratchingOut: boxes beyond the text are ignored", "handwriting.scratchingOut", {"text": "ab", "scratch": {"x": 0, "y": 0, "w": 50, "h": 10},
  "boxes": [[5, 9, 0, 0, 40, 10, False]]})
c("splittingOrJoining: split between d and o", "handwriting.splittingOrJoining", {"text": "uno dos tres", "grid": g, "x": 30, "minY": 0, "maxY": 12})
c("splittingOrJoining: join over the space", "handwriting.splittingOrJoining", {"text": "uno dos tres", "grid": g, "x": 21, "minY": 0, "maxY": 12})
c("splittingOrJoining: join removes a run of spaces", "handwriting.splittingOrJoining", {"text": "uno   dos", "grid": g, "x": 25, "minY": 0, "maxY": 12})
c("splittingOrJoining: too tall", "handwriting.splittingOrJoining", {"text": "uno dos tres", "grid": g, "x": 30, "minY": -20, "maxY": 30})
c("splittingOrJoining: not over the text", "handwriting.splittingOrJoining", {"text": "uno dos tres", "grid": g, "x": 30, "minY": 40, "maxY": 52})
c("splittingOrJoining: far from a boundary", "handwriting.splittingOrJoining", {"text": "uno dos tres", "grid": g, "x": 200, "minY": 0, "maxY": 12})
c("splittingOrJoining: second line", "handwriting.splittingOrJoining", {"text": "uno dos\ntres", "grid": g, "x": 12.5, "minY": 12, "maxY": 24})
c("insertionIndex: grid", "handwriting.insertionIndex", {"text": "uno dos\ntres", "grid": g, "points": [[-5, 6], [2, 6], [4, 6], [13, 5], [100, 6], [7, 18], [100, 30], [0, -40]]})
c("insertionIndex: no boxes", "handwriting.insertionIndex", {"text": "", "grid": g, "points": [[0, 0]]})
for name, inp in [
    ("into the middle of a word", {"text": "hola", "source": "unodos", "index": 3}),
    ("after a space", {"text": "hola", "source": "uno dos", "index": 4}),
    ("at the end", {"text": "hola", "source": "uno"}),
    ("at the start", {"text": "hola", "source": "uno", "index": 0}),
    ("into empty text", {"text": "hola", "source": ""}),
    ("after a line break", {"text": "hola", "source": "uno\ndos", "index": 4}),
    ("index clamped", {"text": "hola", "source": "uno", "index": 99}),
    ("negative index", {"text": "hola", "source": "uno", "index": -3}),
    ("markdown is escaped", {"text": "# 1. *a*", "source": "x", "mode": "markdown"}),
    ("plain is not", {"text": "# 1. *a*", "source": "x", "mode": "plain"}),
    ("after an emoji (UTF-16)", {"text": "b", "source": "a😀c", "index": 3}),
]:
    c("inserting: " + name, "handwriting.inserting", dict({"mode": "plain"}, **inp))
for t in ["# 1. *a* $x$", "1. uno\n- dos", "*a* 2 > 1", "  > cita\n  +1\n10) diez", "\\`code` ~x~ [l](u) a|b _i_", "", "\n\n#", "12a. no\n3.", "mañana a las 10", "a\r\n- b"]:
    c("escapingMarkdown", "handwriting.escapingMarkdown", {"text": t})
for r, e in [("Ecuacion  de", "ecuación de"), ("hola mundx", "hola mundo"), ("", "hola"), ("", ""), ("x", ""), ("MAÑANA a las 10", "mañana a las 10"), ("  hola\tmundo \n", "hola mundo"), ("ecuacion de segundo", "ecuación de segundo grado"), ("completamente distinto", "hola")]:
    c("characterAccuracy", "handwriting.characterAccuracy", {"recognized": r, "expected": e})

json.dump({"cases": cases}, open(out_path, "w"), ensure_ascii=False, indent=1)
print(len(cases))
