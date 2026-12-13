import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Synthesized stylus recordings for the Ink corpus (`conformance/ink/*.json`), written once when recording and
/// missing, then committed: both cores read the stored samples, never this generator.
///
/// A stroke follows a Catmull-Rom path through control points at a minimum-jerk speed profile, sampled at 240 Hz
/// (Apple Pencil) with positional jitter, a pressure ramp with noise, tilt and azimuth wobble, then quantized
/// exactly as storage does (`StrokeBlob.quantized`), so the inputs are what a real device would have stored.
enum InkFixtureSynth {
    // MARK: Random numbers (splitmix64, deterministic)

    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &+ 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }
        /// Roughly normal noise (sum of 4 uniforms), standard deviation ≈ `sd`.
        mutating func noise(_ sd: Double) -> Double {
            (unit() + unit() + unit() + unit() - 2) * sd * 1.732
        }
    }

    struct Pen {
        var hz = 240.0
        var durationMs: Double
        var pressure: Double? = 0.45
        var pressureNoise = 0.02
        var tilt = 35.0
        var azimuth = 120.0
        var jitter = 0.06
        var holdMs = 0.0
        var seed: UInt64
    }

    /// Dense Catmull-Rom polyline through `ctrl`.
    static func spline(_ ctrl: [Point], steps: Int = 24) -> [Point] {
        guard ctrl.count > 1 else { return ctrl }
        var out: [Point] = []
        for i in 0..<(ctrl.count - 1) {
            let p0 = ctrl[max(i - 1, 0)], p1 = ctrl[i], p2 = ctrl[i + 1], p3 = ctrl[min(i + 2, ctrl.count - 1)]
            for s in 0..<steps {
                let t = Double(s) / Double(steps), t2 = t * t, t3 = t2 * t
                func c(_ a: Double, _ b: Double, _ cc: Double, _ d: Double) -> Double {
                    0.5 * (2 * b + (-a + cc) * t + (2 * a - 5 * b + 4 * cc - d) * t2 + (-a + 3 * b - 3 * cc + d) * t3)
                }
                out.append(Point(c(p0.x, p1.x, p2.x, p3.x), c(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        out.append(ctrl[ctrl.count - 1])
        return out
    }

    /// Samples a dense path like a stylus would.
    static func record(_ dense: [Point], _ pen: Pen) -> [StrokePoint] {
        var rng = Rng(state: pen.seed)
        var cum = [0.0]
        for i in 1..<dense.count { cum.append(cum[i - 1] + dense[i].distance(to: dense[i - 1])) }
        let total = cum[cum.count - 1]
        let n = max(1, Int(pen.durationMs / 1000 * pen.hz))
        var out: [StrokePoint] = []
        var seg = 0
        for k in 0...n {
            let tau = Double(k) / Double(n)
            let s = total * (10 * pow(tau, 3) - 15 * pow(tau, 4) + 6 * pow(tau, 5))
            while seg < cum.count - 2 && cum[seg + 1] < s { seg += 1 }
            let l = cum[seg + 1] - cum[seg]
            let f = l > 0 ? (s - cum[seg]) / l : 0
            let a = dense[seg], b = dense[min(seg + 1, dense.count - 1)]
            let x = a.x + (b.x - a.x) * f + rng.noise(pen.jitter)
            let y = a.y + (b.y - a.y) * f + rng.noise(pen.jitter)
            var pressure: Double?
            if let base = pen.pressure {
                let ramp = pow(sin(Double.pi * min(1, max(0, tau * 1.15 - 0.02))), 0.5)
                pressure = min(1, max(0, base * (0.45 + 0.55 * ramp) + rng.noise(pen.pressureNoise)))
            }
            let tilt = pen.tilt + 3 * sin(2 * Double.pi * tau * 1.3) + rng.noise(0.6)
            let az = pen.azimuth + 5 * sin(2 * Double.pi * tau * 0.7) + rng.noise(1)
            out.append(StrokePoint(x: x, y: y, pressure: pressure, tilt: tilt, azimuth: az, time: Double(k) * 1000 / pen.hz))
        }
        if pen.holdMs > 0, let last = out.last {
            let m = Int(pen.holdMs / 1000 * pen.hz)
            for k in 1...max(m, 1) {
                var p = last
                p.x += rng.noise(0.25); p.y += rng.noise(0.25)
                if let pr = p.pressure { p.pressure = min(1, pr + 0.1 * Double(k) / Double(m)) }
                p.time = last.time + Double(k) * 1000 / pen.hz
                out.append(p)
            }
        }
        return (try? StrokeBlob.quantized(out)) ?? out
    }

    static func json(_ pts: [StrokePoint]) -> JSONValue {
        .array(pts.map { p in
            .array([.number(p.x), .number(p.y), p.pressure.map(JSONValue.number) ?? .null, .number(p.tilt),
                    .number(p.azimuth), .number(p.time)])
        })
    }

    static func style(_ tool: InkTool, _ color: String, _ width: Double) -> JSONValue {
        StrokeStyle(tool: tool, color: color, width: width).json
    }

    static func c(_ name: String, _ fn: String, _ input: [String: JSONValue]) -> JSONValue {
        .object(["name": .string(name), "fn": .string(fn), "in": .object(input)])
    }

    static func pts(_ xy: [(Double, Double)]) -> [Point] { xy.map { Point($0.0, $0.1) } }

    // MARK: Recorded strokes

    /// Handwriting and drawing strokes, by name.
    static func strokes() -> [(String, [StrokePoint])] {
        var out: [(String, [StrokePoint])] = []
        // Cursive "l": up-stroke, loop at the top, down to the baseline, exit.
        out.append(("letter-l", record(spline(pts([(100, 200), (112, 170), (120, 130), (114, 112), (104, 120), (106, 160),
                                                    (110, 198), (124, 196)])), Pen(durationMs: 520, seed: 11))))
        // "e": small loop.
        out.append(("letter-e", record(spline(pts([(140, 190), (160, 186), (166, 176), (156, 168), (144, 176), (146, 194),
                                                    (166, 198)])), Pen(durationMs: 360, pressure: 0.55, seed: 12))))
        // "a": bowl, then a cusp back down the right side (sharp reversal).
        out.append(("letter-a", record(spline(pts([(196, 172), (184, 168), (174, 180), (178, 196), (192, 194), (198, 176)]))
                                        + spline(pts([(198, 176), (197, 192), (204, 199)])), Pen(durationMs: 480, pressure: 0.5, seed: 13))))
        // "hola" in one cursive stroke.
        out.append(("word-hola", record(spline(pts([
            (60, 300), (66, 270), (70, 240), (66, 236), (62, 250), (64, 300), (68, 284), (78, 276), (84, 290), (86, 300),
            (96, 296), (100, 282), (110, 278), (116, 290), (108, 300), (98, 292), (104, 280), (116, 280), (124, 260),
            (126, 240), (122, 238), (120, 270), (126, 300), (136, 296), (144, 280), (134, 278), (128, 290), (134, 300),
            (146, 296), (148, 282), (152, 300), (162, 298),
        ]), steps: 16), Pen(durationMs: 1900, pressure: 0.42, tilt: 32, azimuth: 115, seed: 14))))
        // Signature-like scribble: fast loops, long.
        var sig: [Point] = []
        for i in 0...720 {
            let t = Double(i) / 720
            sig.append(Point(60 + 360 * t + 26 * sin(t * 2 * Double.pi * 7), 460 + 34 * sin(t * 2 * Double.pi * 3.5) * cos(t * 2 * Double.pi * 7)
                             + 14 * sin(t * 2 * Double.pi * 11)))
        }
        out.append(("signature", record(sig, Pen(durationMs: 3600, pressure: 0.5, pressureNoise: 0.04, tilt: 38, azimuth: 125,
                                                 jitter: 0.08, seed: 15))))
        // Pencil shading: zigzag hatch, pencil laid low.
        var hatch: [Point] = []
        for i in 0..<9 {
            let x = 320 + Double(i) * 7
            hatch.append(Point(x, i % 2 == 0 ? 560 : 610))
        }
        out.append(("pencil-shading", record(spline(hatch, steps: 10), Pen(durationMs: 900, pressure: 0.3, tilt: 74, azimuth: 135,
                                                                         jitter: 0.1, seed: 16))))
        // Pencil writing (upright).
        out.append(("pencil-writing", record(spline(pts([(320, 680), (330, 650), (342, 690), (352, 652), (364, 688)])),
                                             Pen(durationMs: 600, pressure: 0.6, tilt: 28, seed: 17))))
        // Highlighter: horizontal (no roll), angled path with a 40° barrel roll, vertical.
        out.append(("highlighter-horizontal", record(spline(pts([(60, 720), (140, 721), (240, 719)])),
                                                     Pen(durationMs: 500, pressure: 0.7, tilt: 40, azimuth: 0, jitter: 0.12, seed: 18))))
        out.append(("highlighter-roll", record(spline(pts([(60, 760), (150, 780), (240, 770)])),
                                               Pen(durationMs: 500, pressure: 0.7, tilt: 40, azimuth: 40, jitter: 0.12, seed: 19))))
        out.append(("highlighter-vertical", record(spline(pts([(280, 700), (281, 760), (279, 800)])),
                                                   Pen(durationMs: 400, pressure: 0.7, tilt: 40, azimuth: 0, seed: 20))))
        // Marker and fountain.
        out.append(("marker-curve", record(spline(pts([(420, 120), (470, 90), (520, 140), (560, 100)])),
                                           Pen(durationMs: 500, pressure: 0.65, seed: 21))))
        out.append(("fountain-swash", record(spline(pts([(400, 240), (440, 200), (480, 260), (530, 210), (560, 250)])),
                                             Pen(durationMs: 700, pressure: 0.5, pressureNoise: 0.05, seed: 22))))
        // Mouse (no pressure): fountain taper.
        out.append(("mouse-fountain", record(spline(pts([(400, 320), (460, 300), (520, 330)])),
                                             Pen(hz: 120, durationMs: 400, pressure: nil, tilt: 0, azimuth: 0, jitter: 0, seed: 23))))
        return out
    }

    /// Draw-and-hold shapes (hold cluster at the end), by name, with the expected kind (nil = no shape).
    static func shapeStrokes() -> [(String, String?, [StrokePoint])] {
        var out: [(String, String?, [StrokePoint])] = []
        func rec(_ ctrl: [Point], _ ms: Double, _ seed: UInt64, steps: Int = 24, jitter: Double = 0.15) -> [StrokePoint] {
            record(spline(ctrl, steps: steps), Pen(durationMs: ms, pressure: 0.5, jitter: jitter, holdMs: 600, seed: seed))
        }
        func poly(_ corners: [Point], _ ms: Double, _ seed: UInt64, wobble: Double = 1.2) -> [StrokePoint] {
            // Straight edges with a slight bow, corners slightly rounded.
            var dense: [Point] = []
            var rng = Rng(state: seed)
            for i in 0..<(corners.count - 1) {
                let a = corners[i], b = corners[i + 1]
                let bow = rng.noise(wobble)
                let nx = -(b.y - a.y), ny = b.x - a.x
                let len = hypot(nx, ny)
                for s in 0..<30 {
                    let t = Double(s) / 30
                    let k = sin(Double.pi * t) * bow / max(len, 1)
                    dense.append(Point(a.x + (b.x - a.x) * t + nx * k, a.y + (b.y - a.y) * t + ny * k))
                }
            }
            dense.append(corners[corners.count - 1])
            return record(dense, Pen(durationMs: ms, pressure: 0.5, jitter: 0.15, holdMs: 600, seed: seed &+ 1))
        }
        out.append(("line", "line", rec(pts([(100, 100), (180, 112), (300, 131)]), 420, 31)))
        out.append(("line-horizontal", "line", rec(pts([(100, 200), (200, 202), (320, 205)]), 420, 32)))
        out.append(("arrow", "arrow", poly(pts([(100, 300), (300, 260), (270, 245), (301, 261), (278, 285)]), 900, 33, wobble: 0.6)))
        out.append(("rectangle", "rectangle", poly(pts([(100, 400), (300, 402), (298, 520), (101, 518), (102, 404)]), 1200, 34)))
        let rc = Point(450, 470), ang = 20 * Double.pi / 180
        let rpts = [(-90.0, -50.0), (90, -50), (90, 50), (-90, 50), (-88, -48)].map { p -> Point in
            Point(rc.x + p.0 * cos(ang) - p.1 * sin(ang), rc.y + p.0 * sin(ang) + p.1 * cos(ang))
        }
        out.append(("rectangle-rotated", "rectangle", poly(rpts, 1200, 35)))
        out.append(("rectangle-mid-edge-start", "rectangle", poly(pts([(200, 600), (300, 601), (299, 700), (100, 699),
                                                                        (101, 601), (205, 600)]), 1300, 36)))
        var circle: [Point] = [], ellipse: [Point] = []
        for i in 0...36 {
            let t = Double(i) / 36 * 2 * Double.pi * 1.03
            circle.append(Point(150 + 60 * cos(t) + 1.5 * sin(5 * t), 820 + 60 * sin(t)))
            let ex = 90 * cos(t), ey = 40 * sin(t), r = 30 * Double.pi / 180
            ellipse.append(Point(420 + ex * cos(r) - ey * sin(r), 820 + ex * sin(r) + ey * cos(r)))
        }
        out.append(("circle", "circle", rec(circle, 900, 37, steps: 6)))
        out.append(("ellipse", "ellipse", rec(ellipse, 900, 38, steps: 6)))
        out.append(("triangle", "triangle", poly(pts([(100, 1000), (200, 880), (290, 1002), (103, 998)]), 1000, 39)))
        var pent: [Point] = []
        for i in 0...5 {
            let t = -Double.pi / 2 + Double(i % 5) * 2 * Double.pi / 5
            pent.append(Point(450 + 80 * cos(t), 960 + 80 * sin(t)))
        }
        out.append(("pentagon", "polygon", poly(pent, 1300, 40)))
        // Negative cases.
        var scribble: [Point] = []
        for i in 0...60 {
            let t = Double(i) / 60
            scribble.append(Point(100 + 150 * t + 20 * sin(t * 40), 1150 + 40 * sin(t * 23)))
        }
        out.append(("scribble", nil, rec(scribble, 900, 41, steps: 4)))
        var arc: [Point] = []
        for i in 0...20 {
            let t = Double.pi * 0.2 + Double(i) / 20 * Double.pi * 1.2
            arc.append(Point(450 + 70 * cos(t), 1150 + 70 * sin(t)))
        }
        out.append(("open-arc", nil, rec(arc, 700, 42, steps: 6)))
        out.append(("tiny", nil, rec(pts([(50, 50), (53, 52), (55, 51)]), 200, 43)))
        return out
    }

    // MARK: Files

    static func generateIfMissing(dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files: [(String, () -> JSONValue)] = [
            ("outlines.json", outlinesCorpus), ("smoothing.json", smoothingCorpus), ("eraser.json", eraserCorpus),
            ("lasso.json", lassoCorpus), ("shapes.json", shapesCorpus),
        ]
        for (name, make) in files {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                // Committed corpus: only cases whose name is new are appended (existing cases are never replaced).
                guard case .object(var file) = try JSONValue.parse(Data(contentsOf: url)),
                      case .array(var cases) = file["cases"] ?? .null,
                      case .array(let fresh) = make()["cases"] ?? .null else { continue }
                let names = Set(cases.compactMap { $0["name"]?.stringValue })
                let added = fresh.filter { !names.contains($0["name"]?.stringValue ?? "") }
                if added.isEmpty { continue }
                cases.append(contentsOf: added)
                file["cases"] = .array(cases)
                try (PrettyJSON.string(.object(file)) + "\n").write(to: url, atomically: true, encoding: .utf8)
                continue
            }
            try (PrettyJSON.string(make()) + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Sparse and pressure cases added with the densified outline, the taper as pressure and the pencil's local
    /// pressure (2026-12-09).
    static func sparseCases() -> [JSONValue] {
        var cases: [JSONValue] = []
        func ring(_ n: Int, _ r: Double, pressure: Double?) -> [StrokePoint] {
            (0...n).map { k in
                let a = Double(k) / Double(n) * 2 * Double.pi
                return StrokePoint(x: 100 + r * cos(a), y: 100 + r * sin(a), pressure: pressure, time: Double(k) * 16)
            }
        }
        cases.append(c("sparse-circle-ballpoint", "ink.outline", ["style": style(.ballpoint, "#1C1C1EFF", 2), "points": json(ring(12, 20, pressure: 0.5))]))
        cases.append(c("sparse-circle-mouse-fountain", "ink.outline", ["style": style(.fountain, "#1C1C1EFF", 2.8), "points": json(ring(9, 30, pressure: nil))]))
        let v = [(0.0, 0.0), (8.0, 14.0), (16.0, 28.0), (24.0, 14.0), (32.0, 0.0), (44.0, 6.0), (52.0, 18.0)]
        cases.append(c("sparse-corner-marker", "ink.outline", ["style": style(.marker, "#2B59C3FF", 4),
                                                              "points": json(v.map { StrokePoint(x: $0.0, y: $0.1, pressure: 0.6) })]))
        let s = (0...10).map { k -> StrokePoint in
            let t = Double(k) / 10
            return StrokePoint(x: 10 + 120 * t, y: 50 + 25 * sin(t * 2 * Double.pi), pressure: nil, time: Double(k) * 20)
        }
        cases.append(c("sparse-s-mouse-fountain", "ink.outline", ["style": style(.fountain, "#1C1C1EFF", 1.8), "points": json(s)]))
        let roll = (0...6).map { k in StrokePoint(x: Double(k) * 9, y: 10 + Double(k * k) * 0.8, pressure: 0.5, azimuth: Double(k) * 15) }
        let jump = [(0.0, 0.0), (6.0, 60.0), (12.0, 90.0)].map { StrokePoint(x: 20 + $0.0, y: 20, pressure: 0.5, azimuth: $0.1) }
        cases.append(c("highlighter-roll-jump", "ink.outline", ["style": style(.highlighter, "#FFE15A59", 12), "points": json(jump)]))
        cases.append(c("sparse-highlighter-roll", "ink.outline", ["style": style(.highlighter, "#FFE15A59", 14), "points": json(roll)]))
        let ramp = (0...40).map { k in StrokePoint(x: 10 + Double(k) * 2.5, y: 40 + 6 * sin(Double(k) / 6), pressure: 0.05 + 0.9 * Double(k) / 40, tilt: 20, time: Double(k) * 4) }
        let probes: [JSONValue] = [[12, 40], [35, 41.5], [60, 42], [85, 39], [109, 38.5], [60, 80]].map { .array($0.map { .number($0) }) }
        cases.append(c("pencil-pressure-ramp", "ink.outline", ["style": style(.pencil, "#4A4A4AFF", 1.6), "points": json(ramp),
                                                               "seed": .string("00000000000000ff"), "probes": .array(probes)]))
        cases.append(c("pencil-no-pressure", "ink.outline", ["style": style(.pencil, "#4A4A4AFF", 1.6),
                                                             "points": json(ramp.map { var q = $0; q.pressure = nil; return q }),
                                                             "seed": .string("00000000000000ff"), "probes": .array(probes)]))
        return cases
    }

    /// Precise erasing of pressure-less tapered strokes: the pieces keep the taper as pressure.
    static func taperEraserCases() -> [JSONValue] {
        let mouse = line(0, 0, 100, 0, n: 20, pressure: nil)
        return [
            c("split-mouse-fountain", "eraser.split", ["style": style(.fountain, "#000000FF", 2), "points": json(mouse),
                                                       "path": .array([.array([.number(50), .number(0)])]), "radius": .number(5)]),
            c("split-mouse-fountain-untouched", "eraser.split", ["style": style(.fountain, "#000000FF", 2), "points": json(mouse),
                                                                 "path": .array([.array([.number(50), .number(30)])]), "radius": .number(5)]),
            c("erase-mouse-fountain", "eraser.erase", ["mode": .string("precise"), "radius": .number(4),
                                                       "path": .array([[70, -10], [70, 10]].map { .array($0.map { .number($0) }) }),
                                                       "elements": .array([element("m1", .fountain, "#1C1C1EFF", 2.8, mouse)])]),
        ]
    }

    static func strokeTool(_ name: String) -> (InkTool, String, Double) {
        if name.hasPrefix("pencil") { return (.pencil, "#4A4A4FFF", 1.6) }
        if name.hasPrefix("highlighter") { return (.highlighter, "#FFE15A59", 12) }
        if name.hasPrefix("marker") { return (.marker, "#2B59C3FF", 5) }
        if name.hasPrefix("fountain") || name.hasPrefix("mouse") { return (.fountain, "#1C1C1EFF", 1.8) }
        return (.ballpoint, "#1C1C1EFF", 1.4)
    }

    static func outlinesCorpus() -> JSONValue {
        var cases: [JSONValue] = []
        for (name, points) in strokes() {
            let (tool, color, width) = strokeTool(name)
            cases.append(c(name, "ink.outline", ["style": style(tool, color, width), "points": json(points),
                                                "seed": .string(InkConformance.hex(InkGeometry.seed(forElementId: name)))]))
        }
        // Same handwriting with every tool.
        let hola = strokes().first { $0.0 == "letter-a" }!.1
        for tool in InkTool.allCases {
            cases.append(c("letter-a-\(tool.rawValue)", "ink.outline", ["style": style(tool, tool == .highlighter ? "#7FD1AE59" : "#23395BFF",
                                                                                      InkGeometry.widthPresets(for: tool)[2]),
                                                                         "points": json(hola), "seed": .string("00000000000000ff")]))
        }
        // Edge cases.
        let dot = [StrokePoint(x: 50, y: 50, pressure: 0.5, tilt: 20, azimuth: 90)]
        for tool in InkTool.allCases {
            cases.append(c("dot-\(tool.rawValue)", "ink.outline", ["style": style(tool, "#000000FF", 4), "points": json(dot)]))
        }
        cases.append(c("zero-pressure", "ink.outline", ["style": style(.fountain, "#000000FF", 2),
                                                        "points": json([StrokePoint(x: 0, y: 0, pressure: 0), StrokePoint(x: 20, y: 0, pressure: 0, time: 10),
                                                                        StrokePoint(x: 40, y: 5, pressure: 0, time: 20)])]))
        cases.append(c("duplicate-points", "ink.outline", ["style": style(.ballpoint, "#000000FF", 2),
                                                           "points": json([StrokePoint(x: 10, y: 10, pressure: 0.2), StrokePoint(x: 10, y: 10, pressure: 0.9, time: 8),
                                                                           StrokePoint(x: 10.01, y: 10, pressure: 0.5, time: 16)])]))
        cases.append(c("hairpin", "ink.outline", ["style": style(.marker, "#000000FF", 8),
                                                  "points": json([StrokePoint(x: 0, y: 0, pressure: 0.5), StrokePoint(x: 60, y: 0, pressure: 0.5, time: 50),
                                                                  StrokePoint(x: 0, y: 6, pressure: 0.5, time: 100)])]))
        cases.append(c("right-angles", "ink.outline", ["style": style(.ballpoint, "#000000FF", 3),
                                                       "points": json([StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 0, time: 30),
                                                                       StrokePoint(x: 100, y: 100, time: 60), StrokePoint(x: 0, y: 100, time: 90),
                                                                       StrokePoint(x: 0, y: 0, time: 120)])]))
        cases.append(c("tight-curl", "ink.outline", ["style": style(.marker, "#000000FF", 10),
                                                     "points": json((0..<40).map { i in
                                                         let t = Double(i) * 0.3
                                                         return StrokePoint(x: 200 + 3 * cos(t) + Double(i) * 0.2, y: 200 + 3 * sin(t), pressure: 0.6, time: Double(i) * 4)
                                                     })]))
        cases.append(c("huge-coordinates", "ink.outline", ["style": style(.ballpoint, "#000000FF", 2),
                                                           "points": json([StrokePoint(x: 999_000, y: -999_000, pressure: 0.5),
                                                                           StrokePoint(x: 999_100, y: -998_950, pressure: 0.5, time: 30)])]))
        cases.append(c("huge-width", "ink.outline", ["style": style(.marker, "#000000FF", 500),
                                                     "points": json([StrokePoint(x: 0, y: 0, pressure: 1), StrokePoint(x: 10, y: 10, pressure: 1, time: 30)])]))
        cases.append(c("highlighter-straight", "ink.outline", ["style": style(.highlighter, "#FFE15A59", 14),
                                                               "points": json([StrokePoint(x: 30, y: 60, pressure: 1), StrokePoint(x: 270, y: 60, pressure: 1, time: 120)])]))
        cases.append(c("empty", "ink.outline", ["style": style(.ballpoint, "#000000FF", 2), "points": .array([])]))
        for tool in InkTool.allCases {
            cases.append(c("profile-\(tool.rawValue)", "ink.profile", ["tool": .string(tool.rawValue)]))
            cases.append(c("stored-color-\(tool.rawValue)", "ink.storedColor", ["tool": .string(tool.rawValue), "color": .string("#2b59c3")]))
        }
        for id in ["abcdefghijkmnpqr", "etbasic222222223", ""] { cases.append(c("seed-\(id)", "ink.seed", ["id": .string(id)])) }
        var grainSamples: [JSONValue] = []
        for i in 0..<24 { grainSamples.append(.array([.number(Double(i) * 0.37 - 3), .number(Double(i * i) * 0.11 + 0.5)])) }
        grainSamples.append(.array([.number(1e9), .number(-1e9)]))
        cases.append(c("grain", "ink.grain", ["texture": .object(["seed": .string("0123456789abcdef"), "scale": .number(0.75),
                                                                   "strength": .number(0.55)]), "samples": .array(grainSamples)]))
        cases.append(c("grain-off", "ink.grain", ["texture": .object(["seed": .int(7), "scale": .number(1), "strength": .number(0)]),
                                                  "samples": .array([.array([.number(1), .number(2)])])]))
        // Hit testing.
        let pen = strokes().first { $0.0 == "letter-e" }!.1
        cases.append(c("hit-stroke", "ink.hitTest", ["element": .object(["id": .string("s1"), "kind": .string("stroke"),
                                                                       "data": style(.ballpoint, "#000000FF", 1.4), "points": json(pen)]),
                                                     "tolerance": .number(2),
                                                     "points": .array([[160, 186], [150, 150], [146, 194], [170, 200], [166, 176]].map { .array($0.map { .number($0) }) })]))
        cases.append(c("hit-highlighter", "ink.hitTest", ["element": .object(["id": .string("h1"), "kind": .string("stroke"),
                                                                            "data": style(.highlighter, "#FFE15A59", 12),
                                                                            "points": json([StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 0, time: 50)])]),
                                                          "tolerance": .number(0),
                                                          "points": .array([[50, 5.9], [50, 6.1], [-5, 0], [-6.5, 0]].map { .array($0.map { .number($0) }) })]))
        cases.append(c("hit-image-rotated", "ink.hitTest", ["element": .object(["id": .string("i1"), "kind": .string("image"),
                                                                              "data": ImageData(frame: Rect(x: 0, y: 0, w: 100, h: 20), rotation: 90,
                                                                                                assetId: String(repeating: "a", count: 64)).json]),
                                                            "tolerance": .number(0),
                                                            "points": .array([[50, 45], [90, 10], [50, -39], [50, -41]].map { .array($0.map { .number($0) }) })]))
        cases.append(c("hit-text", "ink.hitTest", ["element": .object(["id": .string("t1"), "kind": .string("text"),
                                                                     "data": TextData(frame: Rect(x: 10, y: 10, w: 100, h: 40), markdown: "hola").json]),
                                                   "tolerance": .number(4),
                                                   "points": .array([[8, 8], [5, 5], [60, 30]].map { .array($0.map { .number($0) }) })]))
        cases.append(contentsOf: sparseCases())
        return .object(["cases": .array(cases)])
    }

    static func smoothingCorpus() -> JSONValue {
        var cases: [JSONValue] = []
        let l = strokes().first { $0.0 == "letter-l" }!.1
        let raw = Array(l.prefix(60))
        for tool in InkTool.allCases {
            cases.append(c("smooth-\(tool.rawValue)", "ink.smooth", ["tool": .string(tool.rawValue), "points": json(raw)]))
        }
        cases.append(c("smooth-short", "ink.smooth", ["tool": .string("ballpoint"),
                                                      "points": json([StrokePoint(x: 0, y: 0, pressure: 0.2), StrokePoint(x: 10, y: 4, pressure: 0.8, time: 4)])]))
        cases.append(c("smooth-mouse", "ink.smooth", ["tool": .string("fountain"),
                                                      "points": json([StrokePoint(x: 0, y: 0), StrokePoint(x: 10, y: 4, time: 8),
                                                                      StrokePoint(x: 20, y: 0, time: 16), StrokePoint(x: 30, y: 6, time: 24)])]))
        for (tool, strength) in [(InkTool.ballpoint, 0.5), (.fountain, 0), (.highlighter, 1), (.pencil, 0.8)] {
            cases.append(c("stabilize-\(tool.rawValue)-\(strength)", "ink.stabilize", ["tool": .string(tool.rawValue),
                                                                                       "strength": .number(strength), "points": json(raw)]))
        }
        cases.append(c("stabilize-single", "ink.stabilize", ["tool": .string("marker"), "points": json([StrokePoint(x: 5, y: 5, pressure: 0.5)])]))
        cases.append(c("straight-line", "ink.straightLine", ["points": json(raw)]))
        cases.append(c("straight-line-single", "ink.straightLine", ["points": json([StrokePoint(x: 1, y: 2)])]))
        return .object(["cases": .array(cases)])
    }

    static func element(_ id: String, _ tool: InkTool, _ color: String, _ width: Double, _ points: [StrokePoint]) -> JSONValue {
        .object(["id": .string(id), "kind": .string("stroke"), "data": style(tool, color, width), "points": json(points)])
    }

    static func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, n: Int = 10, pressure: Double? = 0.5) -> [StrokePoint] {
        (0...n).map { i in
            let t = Double(i) / Double(n)
            return StrokePoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t, pressure: pressure.map { $0 + 0.3 * t },
                               tilt: 20 + 10 * t, azimuth: 350 + 20 * t, time: Double(i) * 8)
        }
    }

    static func eraserCorpus() -> JSONValue {
        var cases: [JSONValue] = []
        let hola = strokes().first { $0.0 == "word-hola" }!.1
        let letterE = strokes().first { $0.0 == "letter-e" }!.1.map { p -> StrokePoint in var q = p; q.x -= 110; q.y -= 120; return q }
        let elements: [JSONValue] = [
            element("ink1", .ballpoint, "#1C1C1EFF", 1.4, line(0, 0, 100, 0)),
            element("hl1", .highlighter, "#FFE15A59", 12, line(0, 40, 100, 40, n: 1)),
            element("ink2", .marker, "#2B59C3FF", 5, line(0, 80, 100, 80)),
            element("letter", .fountain, "#1C1C1EFF", 1.8, letterE),
            .object(["id": .string("txt"), "kind": .string("text"), "data": TextData(frame: Rect(x: 0, y: 0, w: 100, h: 100), markdown: "x").json]),
        ]
        let vertical: [[Double]] = [[50, -20], [50, 120]]
        for mode in EraserMode.allCases {
            cases.append(c("vertical-swipe-\(mode.rawValue)", "eraser.erase", ["mode": .string(mode.rawValue), "radius": .number(3),
                                                                               "path": .array(vertical.map { .array($0.map { .number($0) }) }),
                                                                               "elements": .array(elements)]))
        }
        cases.append(c("tap-precise", "eraser.erase", ["mode": .string("precise"), "radius": .number(8),
                                                       "path": .array([.array([.number(10), .number(2)])]), "elements": .array(elements)]))
        cases.append(c("miss", "eraser.erase", ["mode": .string("stroke"), "radius": .number(3),
                                                "path": .array([.array([.number(500), .number(500)])]), "elements": .array(elements)]))
        cases.append(c("scrub-hola", "eraser.erase", ["mode": .string("precise"), "radius": .number(3),
                                                      "path": .array([[90, 240], [100, 310], [110, 240], [120, 310]].map { .array($0.map { .number($0) }) }),
                                                      "elements": .array([element("hola", .ballpoint, "#1C1C1EFF", 1.4, hola)])]))
        cases.append(c("split-middle", "eraser.split", ["style": style(.ballpoint, "#000000FF", 2), "points": json(line(0, 0, 100, 0)),
                                                        "path": .array([.array([.number(50), .number(0)])]), "radius": .number(5)]))
        cases.append(c("split-two-point-highlighter", "eraser.split", ["style": style(.highlighter, "#FFE15A59", 12),
                                                                       "points": json(line(0, 0, 100, 0, n: 1)),
                                                                       "path": .array([.array([.number(30), .number(-10)]), .array([.number(30), .number(10)])]),
                                                                       "radius": .number(4)]))
        cases.append(c("split-vertical-highlighter", "eraser.split", ["style": style(.highlighter, "#FFE15A59", 12),
                                                                      "points": json(line(0, 0, 0, 100, n: 1)),
                                                                      "path": .array([.array([.number(-10), .number(50)]), .array([.number(10), .number(50)])]),
                                                                      "radius": .number(4)]))
        cases.append(c("split-all", "eraser.split", ["style": style(.ballpoint, "#000000FF", 2), "points": json(line(0, 0, 10, 0)),
                                                     "path": .array([.array([.number(5), .number(0)])]), "radius": .number(20)]))
        cases.append(c("split-untouched", "eraser.split", ["style": style(.ballpoint, "#000000FF", 2), "points": json(line(0, 0, 10, 0)),
                                                           "path": .array([.array([.number(5), .number(50)])]), "radius": .number(3)]))
        cases.append(c("split-tiny-piece-dropped", "eraser.split", ["style": style(.ballpoint, "#000000FF", 1), "points": json(line(0, 0, 20, 0)),
                                                                    "path": .array([.array([.number(9.5), .number(0)])]), "radius": .number(9.2)]))
        cases.append(c("split-dot", "eraser.split", ["style": style(.marker, "#000000FF", 5),
                                                     "points": json([StrokePoint(x: 0, y: 0, pressure: 0.5)]),
                                                     "path": .array([.array([.number(6), .number(0)])]), "radius": .number(3)]))
        cases.append(c("split-azimuth-wrap", "eraser.split", ["style": style(.pencil, "#000000FF", 2),
                                                              "points": json([StrokePoint(x: 0, y: 0, pressure: 0.2, tilt: 10, azimuth: 350, time: 0),
                                                                              StrokePoint(x: 100, y: 0, pressure: 0.6, tilt: 50, azimuth: 10, time: 100)]),
                                                              "path": .array([.array([.number(50), .number(-5)]), .array([.number(50), .number(5)])]),
                                                              "radius": .number(10)]))
        cases.append(contentsOf: taperEraserCases())
        return .object(["cases": .array(cases)])
    }

    static func lassoCorpus() -> JSONValue {
        var cases: [JSONValue] = []
        let asset = String(repeating: "ab", count: 32)
        let math = MathCache(tex: "x^2", display: false, svg: "<svg/>", width: 20, height: 10, depth: 2)
        let mixed: [JSONValue] = [
            element("inside", .ballpoint, "#1C1C1EFF", 1.4, line(20, 20, 80, 30)),
            element("half", .fountain, "#1C1C1EFF", 1.4, line(60, 60, 140, 60)),
            element("crossing", .ballpoint, "#1C1C1EFF", 1.4, line(90, 10, 160, 10)),
            element("outside", .pencil, "#4A4A4FFF", 1.6, line(200, 200, 260, 220)),
            element("marker-near-edge", .marker, "#2B59C3FF", 8, line(104, 90, 160, 90)),
            element("hl", .highlighter, "#FFE15A59", 12, line(10, 50, 90, 50, n: 1)),
            .object(["id": .string("text-center-in"), "kind": .string("text"),
                     "data": TextData(frame: Rect(x: 60, y: 70, w: 70, h: 20), markdown: "$x^2$", math: [math]).json]),
            .object(["id": .string("text-out"), "kind": .string("text"),
                     "data": TextData(frame: Rect(x: 85, y: 120, w: 100, h: 40), markdown: "fuera").json]),
            .object(["id": .string("image-area"), "kind": .string("image"),
                     "data": ImageData(frame: Rect(x: -40, y: 10, w: 100, h: 40), rotation: 0, assetId: asset).json]),
            .object(["id": .string("image-rotated"), "kind": .string("image"),
                     "data": ImageData(frame: Rect(x: 20, y: 150, w: 120, h: 20), rotation: 90, crop: Rect(x: 0, y: 0, w: 10, h: 5), assetId: asset).json]),
        ]
        let square: [[Double]] = [[0, 0], [100, 0], [100, 100], [0, 100]]
        func poly(_ p: [[Double]]) -> JSONValue { .array(p.map { .array($0.map { .number($0) }) }) }
        cases.append(c("square", "lasso.select", ["polygon": poly(square), "elements": .array(mixed)]))
        cases.append(c("square-filter-text-images", "lasso.select", ["polygon": poly(square), "elements": .array(mixed),
                                                                     "filter": .array([.string("text"), .string("images")])]))
        cases.append(c("square-filter-highlighter", "lasso.select", ["polygon": poly(square), "elements": .array(mixed),
                                                                     "filter": .array([.string("highlighter")])]))
        cases.append(c("free-form", "lasso.select", ["polygon": poly([[10, 5], [70, 0], [95, 45], [60, 80], [15, 70], [0, 40]]),
                                                     "elements": .array(mixed)]))
        cases.append(c("self-intersecting", "lasso.select", ["polygon": poly([[0, 0], [100, 100], [100, 0], [0, 100]]),
                                                             "elements": .array(mixed)]))
        cases.append(c("degenerate", "lasso.select", ["polygon": poly([[0, 0], [100, 100]]), "elements": .array(mixed)]))
        cases.append(c("tap-image", "lasso.tap", ["point": .array([.number(80), .number(100)]), "elements": .array(mixed)]))
        cases.append(c("tap-stroke", "lasso.tap", ["point": .array([.number(50), .number(26)]), "elements": .array(mixed),
                                                   "tolerance": .number(2), "includeStrokes": .bool(true)]))
        cases.append(c("tap-nothing", "lasso.tap", ["point": .array([.number(500), .number(500)]), "elements": .array(mixed)]))
        cases.append(c("bounds", "lasso.selectionBounds", ["elements": .array(Array(mixed.prefix(3)))]))
        let shapeEl: JSONValue = .object(["id": .string("shape"), "kind": .string("stroke"),
                                          "data": StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2,
                                                              shape: StrokeShape(kind: "ellipse", params: .object(["cx": .number(50), "cy": .number(50), "rx": .number(30),
                                                                                                                  "ry": .number(20), "rotation": .number(0)]))).json,
                                          "points": json(ShapeFitter.points(for: .ellipse, params: .object(["cx": .number(50), "cy": .number(50),
                                                                                                         "rx": .number(30), "ry": .number(20)])))])
        let sel: [JSONValue] = [mixed[0], mixed[5], mixed[6], mixed[9], shapeEl]
        cases.append(c("translate", "lasso.transform", ["elements": .array(sel), "transform": .object(["tx": .number(12.5), "ty": .number(-3)])]))
        cases.append(c("scale-2x-about-center", "lasso.transform", ["elements": .array(sel),
                                                                    "gesture": .object(["pivot": .array([.number(50), .number(50)]), "sx": .number(2), "sy": .number(2)])]))
        cases.append(c("scale-no-widths", "lasso.transform", ["elements": .array(sel), "scaleWidths": .bool(false),
                                                              "gesture": .object(["pivot": .array([.number(0), .number(0)]), "sx": .number(0.5), "sy": .number(0.5)])]))
        cases.append(c("rotate-30", "lasso.transform", ["elements": .array(sel),
                                                        "gesture": .object(["pivot": .array([.number(50), .number(50)]), "degrees": .number(30), "dx": .number(5)])]))
        cases.append(c("non-uniform", "lasso.transform", ["elements": .array(sel),
                                                          "gesture": .object(["pivot": .array([.number(0), .number(0)]), "sx": .number(2), "sy": .number(1)])]))
        cases.append(c("out-of-range", "lasso.transform", ["elements": .array([mixed[0]]), "transform": .object(["tx": .number(2e6)])]))
        cases.append(c("recolor", "lasso.recolor", ["elements": .array(sel), "color": .string("#d9534f")]))
        cases.append(c("recolor-invalid", "lasso.recolor", ["elements": .array([mixed[0]]), "color": .string("rojo")]))
        cases.append(c("rewidth", "lasso.rewidth", ["elements": .array(sel), "width": .number(3)]))
        cases.append(c("rewidth-clamped", "lasso.rewidth", ["elements": .array([mixed[0]]), "width": .number(1000)]))
        cases.append(c("duplicate", "lasso.duplicate", ["elements": .array(sel), "dx": .number(20), "dy": .number(20)]))
        cases.append(c("pasteboard", "lasso.pasteboard", ["elements": .array([mixed[0], mixed[6], mixed[8]])]))
        cases.append(c("pasteboard-bad-format", "lasso.pasteboard", ["text": .string("{\"format\":\"otro\",\"version\":1,\"elements\":[]}")]))
        cases.append(c("pasteboard-not-json", "lasso.pasteboard", ["text": .string("hola")]))
        cases.append(c("pasteboard-bad-stroke", "lasso.pasteboard",
                       ["text": .string("{\"elements\":[{\"data\":{\"color\":\"#000000FF\",\"tool\":\"ballpoint\",\"width\":1},\"kind\":\"stroke\",\"stroke\":\"TEJTMQ==\"}],\"format\":\"libreta-elements\",\"version\":1}")]))
        return .object(["cases": .array(cases)])
    }

    static func shapesCorpus() -> JSONValue {
        var cases: [JSONValue] = []
        for (name, expected, points) in shapeStrokes() {
            var input: [String: JSONValue] = ["points": json(points)]
            input["expect"] = expected.map(JSONValue.string) ?? .null
            cases.append(c(name, "shape.fit", input))
        }
        let rect = shapeStrokes().first { $0.0 == "rectangle" }!.2
        cases.append(c("rectangle-strict", "shape.fit", ["points": json(rect), "thresholds": .object(["maxRelativeError": .number(0.001)])]))
        let lastT = rect.last!.time
        cases.append(c("hold-yes", "shape.hold", ["points": json(rect), "now": .number(lastT + 10)]))
        cases.append(c("hold-too-soon", "shape.hold", ["points": json(Array(rect.dropLast(100))), "now": .number(rect[rect.count - 101].time + 100)]))
        cases.append(c("hold-not-moved", "shape.hold", ["points": json([StrokePoint(x: 0, y: 0), StrokePoint(x: 1, y: 0, time: 900)]), "now": .number(1000)]))
        let params: [(String, JSONValue)] = [
            ("line", .object(["x1": .number(0), "y1": .number(0), "x2": .number(100), "y2": .number(50)])),
            ("arrow", .object(["x1": .number(0), "y1": .number(0), "x2": .number(100), "y2": .number(0), "head": .number(20)])),
            ("arrow", .object(["x1": .number(0), "y1": .number(0), "x2": .number(0), "y2": .number(40)])),
            ("rectangle", .object(["points": .array([[0, 0], [80, 0], [80, 40], [0, 40]].map { .array($0.map { .number($0) }) })])),
            ("triangle", .object(["points": .array([[0, 0], [80, 0], [40, 60]].map { .array($0.map { .number($0) }) })])),
            ("circle", .object(["cx": .number(50), "cy": .number(50), "rx": .number(10), "ry": .number(10), "rotation": .number(0)])),
            ("ellipse", .object(["cx": .number(50), "cy": .number(50), "rx": .number(200), "ry": .number(80), "rotation": .number(45)])),
            ("ellipse", .object(["cx": .string("x")])),
        ]
        for (i, (kind, p)) in params.enumerated() {
            cases.append(c("points-\(i)-\(kind)", "shape.points", ["kind": .string(kind), "params": p]))
        }
        let rot: JSONValue = .object(["a": .number(0), "b": .number(2), "c": .number(-2), "d": .number(0), "tx": .number(10), "ty": .number(5)])
        for (kind, p) in params.prefix(7) {
            cases.append(c("transform-\(kind)", "shape.transform", ["kind": .string(kind), "params": p, "transform": rot]))
        }
        cases.append(c("transform-circle-nonuniform", "shape.transform", ["kind": .string("circle"), "params": params[5].1,
                                                                          "transform": .object(["a": .number(2), "d": .number(1)])]))
        cases.append(c("transform-unknown", "shape.transform", ["kind": .string("star"), "params": .object([:]), "transform": rot]))
        return .object(["cases": .array(cases)])
    }
}
