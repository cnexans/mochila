import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Canonical JSON, parser, ids, sort keys, stroke blobs, Markdown → plain text, titles.
final class PureTests: XCTestCase {
    // MARK: Canonical JSON

    func test_canonicalNumbers() {
        let cases: [(Double, String)] = [
            (0, "0"), (-0.0, "0"), (1, "1"), (-3, "-3"), (12.5, "12.5"), (0.1, "0.1"), (595.28, "595.28"),
            (841.89, "841.89"), (1.0 / 3.0, "0.3333333333333333"), (1e-7, "1e-7"), (1.5e-7, "1.5e-7"), (0.000001, "0.000001"),
            (1e21, "1e+21"), (123456789012, "123456789012"), (1796777523903, "1796777523903"), (2.5e-5, "0.000025"),
            (Double.greatestFiniteMagnitude, "1.7976931348623157e+308"), (5e-324, "5e-324"), (-1.25, "-1.25"),
        ]
        for (v, s) in cases { XCTAssertEqual(CanonicalJSON.number(v), s, "\(v)") }
    }

    func test_canonicalRoundTripsEveryDouble() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            let v = Double(bitPattern: rng.next() & 0x7FEF_FFFF_FFFF_FFFF)
            XCTAssertEqual(Double(CanonicalJSON.number(v)), v)
            let w = Double(Int64.random(in: -100_000...100_000, using: &rng)) / 100
            XCTAssertEqual(Double(CanonicalJSON.number(w)), w)
        }
    }

    func test_canonicalStringsAndKeyOrder() throws {
        let v: JSONValue = .object(["b": .string("a/\"\\\n\t\u{1}é😀"), "a": .array([.null, .bool(true), .number(2)]), "B": .int(1)])
        XCTAssertEqual(CanonicalJSON.string(v), "{\"B\":1,\"a\":[null,true,2],\"b\":\"a/\\\"\\\\\\n\\t\\u0001é😀\"}")
        XCTAssertEqual(try JSONValue.parse(CanonicalJSON.string(v)), v)
    }

    func test_parserIsStrict() {
        for bad in ["", "{", "[1,]", "{\"a\":1,\"a\":2}", "01", "1.", ".5", "1e400", "\"\\ud800\"", "\"a\u{1}\"", "tru", "[1] x",
                    "{\"a\" 1}", "NaN", "\u{FEFF}{}"] {
            XCTAssertThrowsError(try JSONValue.parse(bad), bad) { e in
                XCTAssertEqual((e as? LibretaError)?.code, .invalid)
                XCTAssertTrue((e as? LibretaError)?.message.hasPrefix("JSON no válido") ?? false)
            }
        }
        XCTAssertEqual(try JSONValue.parse(" {\"a\": [1, -2.5e2, \"\\u00e9\\ud83d\\ude00\"]} "),
                       .object(["a": .array([.number(1), .number(-250), .string("é😀")])]))
        let deep = String(repeating: "[", count: 600) + String(repeating: "]", count: 600)
        XCTAssertThrowsError(try JSONValue.parse(deep))
    }

    // MARK: Ids

    func test_ids() {
        let id = IDGenerator.make()
        XCTAssertTrue(IDGenerator.isID(id))
        XCTAssertEqual(id.count, 16)
        XCTAssertFalse(id.contains { "lo01".contains($0) })
        XCTAssertFalse(IDGenerator.isID("abc"))
        XCTAssertTrue(IDGenerator.isAssetID(String(repeating: "a", count: 64)))
        XCTAssertFalse(IDGenerator.isAssetID(String(repeating: "A", count: 64)))
    }

    // MARK: Sort keys

    func test_sortKeys_knownValues() throws {
        XCTAssertEqual(try SortKey.between(nil, nil), "a0")
        XCTAssertEqual(try SortKey.between("a0", nil), "a1")
        XCTAssertEqual(try SortKey.between(nil, "a0"), "Zz")
        XCTAssertEqual(try SortKey.between("a0", "a1"), "a0V")
        XCTAssertEqual(try SortKey.between("a1", "a2"), "a1V")
        XCTAssertEqual(try SortKey.between("a0V", "a1"), "a0l")
        XCTAssertEqual(try SortKey.between("Zz", "a0"), "ZzV")
        XCTAssertEqual(try SortKey.between("Zz", "a1"), "a0")
        XCTAssertEqual(try SortKey.between("az", nil), "b00")
        XCTAssertEqual(try SortKey.between("a0", "a0V"), "a0G")
        XCTAssertEqual(try SortKey.between("b125", "b129"), "b127")
        XCTAssertEqual(try SortKey.between(nil, nil, count: 3), ["a0", "a1", "a2"])
        XCTAssertEqual(try SortKey.between("a0", "a1", count: 3), ["a0G", "a0V", "a0l"])
        XCTAssertEqual(try SortKey.between(nil, "a0", count: 2), ["Zy", "Zz"])
    }

    func test_sortKeys_errors() {
        XCTAssertThrowsError(try SortKey.between("a1", "a0"))
        XCTAssertThrowsError(try SortKey.between("a0", "a0"))
        XCTAssertThrowsError(try SortKey.between("a00", nil))
        XCTAssertThrowsError(try SortKey.between("a", nil))
        XCTAssertThrowsError(try SortKey.between("a0!", nil))
        XCTAssertThrowsError(try SortKey.between("A" + String(repeating: "0", count: 26), nil))
    }

    func test_sortKeys_randomInsertionsStayOrdered() throws {
        var keys = [try SortKey.between(nil, nil)]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let i = Int.random(in: 0...keys.count, using: &rng)
            let k = try SortKey.between(i == 0 ? nil : keys[i - 1], i == keys.count ? nil : keys[i])
            keys.insert(k, at: i)
        }
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertTrue(keys.allSatisfy(SortKey.isValid))
    }

    /// The package's recursive midpoint (before review round 5), kept as the reference for the iterative one.
    private func referenceMidpoint(_ a: String, _ b: String?) -> String {
        let digits = SortKey.digits
        let aa = Array(a)
        if let b {
            let bb = Array(b)
            var n = 0
            while n < bb.count, (n < aa.count ? aa[n] : "0") == bb[n] { n += 1 }
            if n > 0 { return String(bb[0..<n]) + referenceMidpoint(String(aa.dropFirst(min(n, aa.count))), String(bb.dropFirst(n))) }
        }
        let digitA = aa.isEmpty ? 0 : digits.firstIndex(of: aa[0])!
        let digitB = b.map { $0.isEmpty ? -1 : digits.firstIndex(of: Array($0)[0])! } ?? digits.count
        if digitB - digitA > 1 { return String(digits[(digitA + digitB + 1) / 2]) }
        if let b, b.count > 1 { return String(b.prefix(1)) }
        return String(digits[digitA]) + referenceMidpoint(String(aa.dropFirst()), nil)
    }

    func test_sortKeys_iterativeMidpointMatchesTheRecursiveOne() throws {
        var rng = SplitMix64(seed: 0x5eed)
        let digits = SortKey.digits
        func fraction() -> String {
            let n = Int(rng.next() % 8)
            var s = String((0..<n).map { _ in digits[Int(rng.next() % 62)] })
            // Runs of the extreme digits exercise the carry paths.
            if rng.next() % 3 == 0 { s += String(repeating: rng.next() % 2 == 0 ? "z" : "0", count: Int(rng.next() % 5)) }
            while s.last == "0" { s.removeLast() }
            return s
        }
        for _ in 0..<20_000 {
            let x = fraction(), y = fraction()
            let (a, b) = x < y ? (x, y) : (y, x)
            XCTAssertEqual(try SortKey.midpoint(a, nil), referenceMidpoint(a, nil), "\(a)")
            if a < b { XCTAssertEqual(try SortKey.midpoint(a, b), referenceMidpoint(a, b), "\(a) \(b)") }
        }
    }

    /// Review round 5: hostile `.libreta` keys of 200 KB hung the CLI (quadratic midpoint) or overflowed the stack.
    func test_sortKeys_lengthIsCappedAndLongKeysAreFast() throws {
        let hostile = "a0" + String(repeating: "z", count: 200_000)
        XCTAssertFalse(SortKey.isValid(hostile))
        XCTAssertThrowsError(try SortKey.between(hostile, "a1")) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "Clave de orden demasiado larga (máximo 4096 caracteres)")
        }
        let longest = "a0" + String(repeating: "z", count: SortKey.maxLength - 2)
        XCTAssertTrue(SortKey.isValid(longest))
        XCTAssertThrowsError(try SortKey.between(longest, "a1"))  // the key between would be 4097 long
        let start = Date()
        for _ in 0..<200 {
            let k = try SortKey.between("a0" + String(repeating: "z", count: 4000), "a1")
            XCTAssertEqual(k.count, 4003)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        // The midpoint itself is linear even beyond the cap (no recursion: no stack overflow).
        XCTAssertEqual(try SortKey.midpoint(String(repeating: "z", count: 1_000_000), nil).count, 1_000_001)
    }

    // MARK: Stroke blob

    func test_strokeBlob_exactBytes() throws {
        let pts = [StrokePoint(x: 10, y: 20, pressure: 0.5, tilt: 45, azimuth: 90, time: 0),
                   StrokePoint(x: 10.05, y: 19.95, pressure: 1, tilt: 0, azimuth: 359.9, time: 8.4)]
        let blob = try StrokeBlob.encode(pts)
        // LBS1, count 2 LE, flags 0, then: x 200 → zz 400 (0x90 0x03), y 400 → zz 800 (0xA0 0x06), p 128, tilt 128,
        // az 64, dt 0; then dx +1 → 2, dy -1 → 1, p 255, tilt 0, az 0 (wraps), dt 8.
        XCTAssertEqual([UInt8](blob), [0x4C, 0x42, 0x53, 0x31, 2, 0, 0, 0, 0,
                                       0x90, 0x03, 0xA0, 0x06, 128, 128, 64, 0,
                                       2, 1, 255, 0, 0, 8])
        let (decoded, absent) = try StrokeBlob.decode(blob)
        XCTAssertFalse(absent)
        XCTAssertEqual(decoded[1].x, 10.05)
        XCTAssertEqual(decoded[1].y, 19.95)
        XCTAssertEqual(decoded[0].pressure!, 128.0 / 255, accuracy: 1e-12)
        XCTAssertEqual(decoded[1].time, 8)
        XCTAssertEqual(decoded[0].azimuth, 90)
    }

    func test_strokeBlob_pressureAbsentAndQuantization() throws {
        let pts = (0..<50).map { i in StrokePoint(x: Double(i) * 0.333, y: -Double(i) * 1.017, time: Double(i) * 4.16) }
        let blob = try StrokeBlob.encode(pts)
        XCTAssertEqual(blob[8], 1, "pressure-absent flag")
        let q = try StrokeBlob.quantized(pts)
        XCTAssertTrue(q.allSatisfy { $0.pressure == nil })
        XCTAssertEqual(try StrokeBlob.encode(q), blob, "quantized points re-encode to the same bytes")
        for (a, b) in zip(pts, q) {
            XCTAssertEqual(a.x, b.x, accuracy: 0.025 + 1e-9)
            XCTAssertEqual(a.y, b.y, accuracy: 0.025 + 1e-9)
        }
        // Half-away-from-zero rounding of the 1/20 grid.
        XCTAssertEqual(try StrokeBlob.quantized([StrokePoint(x: 0.025, y: -0.025)])[0].x, 0.05)
        XCTAssertEqual(try StrokeBlob.quantized([StrokePoint(x: 0.025, y: -0.025)])[0].y, -0.05)
        // Time never goes backwards.
        let back = try StrokeBlob.quantized([StrokePoint(x: 0, y: 0, time: 10), StrokePoint(x: 1, y: 1, time: 5)])
        XCTAssertEqual(back.map(\.time), [10, 10])
    }

    func test_strokeBlob_rejectsMalformed() throws {
        let good = try StrokeBlob.encode([StrokePoint(x: 1, y: 1, pressure: 0.5)])
        var cases: [Data] = [Data(), Data("LBS2".utf8) + good.dropFirst(4), good.dropLast(), good + Data([0])]
        var flags = good; flags[8] = 2; cases.append(flags)
        var count = good; count[4] = 0xFF; count[5] = 0xFF; cases.append(count)
        cases.append(Data([0x4C, 0x42, 0x53, 0x31, 1, 0, 0, 0, 0] + Array(repeating: 0xFF, count: 11) + [0, 0, 0, 0, 0]))
        for c in cases {
            XCTAssertThrowsError(try StrokeBlob.decode(c)) { e in
                XCTAssertEqual((e as? LibretaError)?.code, .invalid)
                XCTAssertTrue((e as? LibretaError)?.message.hasPrefix("Trazo dañado") ?? false)
            }
        }
        XCTAssertThrowsError(try StrokeBlob.encode([StrokePoint(x: .nan, y: 0)]))
        XCTAssertThrowsError(try StrokeBlob.encode([StrokePoint(x: 2e6, y: 0)]))
    }

    // MARK: Markdown → plain text

    func test_markdownPlain() {
        let md = """
        # Física *II*

        - [x] **Leyes** de _Newton_ y ~~Kepler~~
        > Cita con [enlace](https://ejemplo.com) y ![foto](a.png)
        1. Energía: $E = mc^2$ y snake_case
        $$
        \\int_0^1 x\\,dx
        $$
        | a | b |
        |---|:-:|
        | 1 | 2 |
        ```swift
        let x = *y*
        ```
        ---
        Precio \\$5 y `código`
        """
        XCTAssertEqual(MarkdownPlain.plainText(md), """
        Física II

        Leyes de Newton y Kepler
        Cita con enlace y foto
        Energía: E = mc^2 y snake_case
        \\int_0^1 x\\,dx
        a b
        1 2
        let x = *y*
        Precio $5 y código
        """)
    }

    /// Hostile Markdown (deep link nesting, runs of unmatched `[`, `<` and `$`, many formulas on one line) is
    /// indexed in linear time: plainText runs inside write transactions for texts up to `maxTextBytes`.
    func test_markdownPlain_hostileInputIsLinear() {
        let n = 40_000
        let cases: [(String, String)] = [
            ("nested links", String(repeating: "[", count: n) + "x" + String(repeating: "](y)", count: n)),
            ("nested images", String(repeating: "![", count: n / 2) + "x" + String(repeating: "](y)", count: n / 2)),
            ("unmatched [", String(repeating: "[", count: 300_000)),
            ("unmatched <", String(repeating: "<", count: 300_000) + "http://x"),
            ("unclosed $", String(repeating: "$\\$", count: 100_000)),
            ("unclosed $$", String(repeating: "$$\\$", count: 80_000)),
            ("stray placeholders", String(repeating: "\u{E000}1", count: 100_000)),
            ("many formulas", (0..<20_000).map { "$x_{\($0)}$" }.joined(separator: " ")),
        ]
        for (name, text) in cases {
            let start = Date()
            let plain = MarkdownPlain.plainText(text)
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertFalse(plain.isEmpty, name)
            XCTAssertLessThan(elapsed, 3, "\(name): \(elapsed) s")
        }
        // Past the depth cap links stay literal; the first `maxLinkDepth` levels are still links.
        let deep = MarkdownPlain.plainText(String(repeating: "[", count: 40) + "x" + String(repeating: "](y)", count: 40))
        XCTAssertEqual(deep, String(repeating: "[", count: 8) + "x" + String(repeating: "](y)", count: 8))
        // A stray private-use placeholder with a negative index used to crash.
        XCTAssertEqual(MarkdownPlain.plainText("a \u{E000}-1\u{E001} $b$"), "a -1\u{E001} b")
    }

    /// A custom page of 14400 pt with `dots` or `isometric` builds a bounded display list (it used to be ~1M dots,
    /// 1.3 GB and ~20 s to render); tiles get only their part of the lattice.
    func test_paperDotsAreBounded() {
        for t in [PaperTemplate.dots, .isometric] {
            let paper = PaperSpec(template: t, color: .white, width: 14400, height: 14400)
            let start = Date()
            let whole = PaperGeometry.layout(for: paper)
            XCTAssertLessThanOrEqual(whole.dots.count, PaperGeometry.maxDots)
            XCTAssertGreaterThan(whole.dots.count, PaperGeometry.maxDots / 2)
            let tile = PaperGeometry.layout(for: paper, visibleRect: Rect(x: 7000, y: 7000, w: 512, h: 512))
            XCTAssertLessThan(tile.dots.count, 2000)
            XCTAssertTrue(tile.dots.allSatisfy { abs($0.center.x - 7256) < 300 && abs($0.center.y - 7256) < 300 })
            XCTAssertLessThan(Date().timeIntervalSince(start), 2, "\(t)")
        }
        // On standard pages the tile's dots are exactly the whole page's dots that fall in it.
        let a4 = PaperSpec(template: .dots, color: .white, size: .a4, orientation: .portrait)
        let r = Rect(x: 100, y: 200, w: 140, h: 90)
        let inRect = PaperGeometry.layout(for: a4).dots.filter { r.contains($0.center) }
        let tile = PaperGeometry.layout(for: a4, visibleRect: r).dots
        XCTAssertEqual(tile.filter { r.contains($0.center) }, inRect)
    }

    /// A text box caches at most 500 distinct formulas and 8 MB of SVG (it used to cache every formula of a 1 MB
    /// Markdown: hundreds of MB in one element); the rest are shown as TeX with `MathTypesetter.tooManyFormulas`.
    func test_mathRefreshIsCapped() throws {
        let typesetter = try MathTypesetter.shared()
        let probe = try typesetter.typeset(tex: "x^2", display: false)
        func entry(_ i: Int, pad: Int = 0) -> MathCache {
            var m = probe
            m.tex = "x_{\(i)}"
            if pad > 0 { m.svg = m.svg.replacingOccurrences(of: "</svg>", with: "<!--" + String(repeating: "x", count: pad) + "--></svg>") }
            return m
        }
        let markdown = (0..<700).map { "$x_{\($0)}$" }.joined(separator: " ")
        let many = TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: markdown, math: (0..<700).map { entry($0) })
        let start = Date()
        let refreshed = typesetter.refresh(many)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(refreshed.math.count, Limits.maxFormulasPerText)
        XCTAssertEqual(refreshed.math.last?.tex, "x_{499}")
        XCTAssertEqual(MathTypesetter.formulaNotice(markdown: markdown), MathTypesetter.tooManyFormulas)
        XCTAssertNoThrow(try TextData(json: refreshed.json))
        XCTAssertThrowsError(try TextData(json: many.json))
        // Byte budget: four formulas of ~1.9 MB fit, the fifth does not.
        let big = TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: (0..<6).map { "$x_{\($0)}$" }.joined(separator: " "),
                           math: (0..<6).map { entry($0, pad: 1_900_000) })
        XCTAssertNotNil(MathSVG.rescaled(big.math[0], fontSize: 14))
        let capped = typesetter.refresh(big)
        XCTAssertEqual(capped.math.count, 4)
        XCTAssertNoThrow(try TextData(json: capped.json))
        XCTAssertThrowsError(try TextData(json: big.json)) { XCTAssertTrue("\($0)".contains("ocupan demasiado")) }
    }

    /// Review round 5: a formula too large to store (`\rule{100000em}{1em}` is 1.4e6 pt wide) is left out, so the
    /// text box still saves; also when a cached formula only grows out of range at a larger size.
    func test_mathOutOfRangeIsLeftOut() throws {
        let typesetter = try MathTypesetter.shared()
        XCTAssertThrowsError(try typesetter.typeset(tex: "\\rule{100000em}{1em}", display: false)) {
            XCTAssertEqual(($0 as? MathError)?.message, MathTypesetter.tooLarge)
        }
        let text = TextData(frame: Rect(x: 0, y: 0, w: 100, h: 20), markdown: "$\\rule{100000em}{1em}$ y $x$")
        let refreshed = typesetter.refresh(text)
        XCTAssertEqual(refreshed.math.map(\.tex), ["x"])
        XCTAssertNoThrow(try TextData(json: refreshed.json))
        // Cached at 14 pt (70 000 pt wide), out of range at 400 pt: dropped, never stored.
        let wide = try typesetter.typeset(tex: "\\rule{5000em}{1em}", display: false)
        var big = TextData(frame: Rect(x: 0, y: 0, w: 100, h: 20), markdown: "$\\rule{5000em}{1em}$", math: [wide])
        XCTAssertEqual(typesetter.refresh(big).math.count, 1)
        big.size = 400
        XCTAssertEqual(typesetter.refresh(big).math, [])
    }

    // MARK: Titles

    func test_titles() {
        XCTAssertEqual(Titles.sanitize("  Física\n\tII  "), "Física II")
        XCTAssertNil(Titles.sanitize(" \n "))
        XCTAssertEqual(Titles.sanitize(String(repeating: "á", count: 300))?.unicodeScalars.count, 200)
        XCTAssertEqual(Titles.collationKey("Él Árbol"), "el arbol")
    }

    // MARK: Models

    func test_paperSpec() throws {
        let p = PaperSpec(template: .grid5, color: .black, size: .letter, orientation: .landscape)
        XCTAssertEqual(p.width, 792)
        XCTAssertEqual(p.height, 612)
        XCTAssertEqual(try PaperSpec(json: p.json), p)
        // Standard sizes recompute width/height; custom keeps them.
        var j = p.json.objectValue!
        j["width"] = .number(1)
        XCTAssertEqual(try PaperSpec(json: .object(j)).width, 792)
        let custom = PaperSpec(template: .blank, color: .white, width: 300, height: 400)
        XCTAssertEqual(try PaperSpec(json: custom.json), custom)
        XCTAssertThrowsError(try PaperSpec(json: .object(["template": .string("lined")])))
        XCTAssertEqual(PaperSpec.default.json.description,
                       "{\"color\":\"organic\",\"height\":841.89,\"margin\":false,\"orientation\":\"portrait\",\"size\":\"a4\",\"template\":\"ruled-medium\",\"width\":595.28}")
    }

    func test_coverAndBackground() throws {
        XCTAssertEqual(CoverSpec.default.json.description, "{\"color\":\"#2F4A3A\",\"design\":\"classic-green\",\"showTitle\":true}")
        XCTAssertThrowsError(try CoverSpec(json: .object(["design": .string("photo"), "color": .string("#000000")])))
        XCTAssertEqual(CoverDesign.vectorDesigns.count, 16)
        let bg = PageBackground.pdf(assetId: String(repeating: "a", count: 64), pageIndex: 3)
        XCTAssertEqual(try PageBackground(json: bg.json), bg)
        XCTAssertEqual(try PageBackground(json: .null), PageBackground.none)
        XCTAssertThrowsError(try PageBackground(json: .object(["kind": .string("pdf"), "assetId": .string("x"), "pageIndex": .int(0)])))
    }

    func test_colors() {
        XCTAssertEqual(RGBAColor(hex: "#1c1c1e")?.hex, "#1C1C1EFF")
        XCTAssertEqual(RGBAColor(hex: "#FF000080")?.a, 128)
        XCTAssertNil(RGBAColor(hex: "1C1C1E"))
        XCTAssertNil(RGBAColor(hex: "#12345"))
        XCTAssertNil(RGBAColor(hex: "#GG0000"))
    }

    func test_ftsQuery() {
        XCTAssertEqual(LibretaStore.ftsQuery("  newton \"ley\"  "), "\"newton\"* \"ley\"*")
        XCTAssertNil(LibretaStore.ftsQuery("  \"\" "))
    }
}

final class CanonicalNumberTests: XCTestCase {
    /// `digits` (shortest-closest, from Swift's description) agrees with the precision-search definition on
    /// random doubles of every magnitude, and always round-trips.
    func test_digits_matchReferenceAndRoundTrip() {
        var rng = SystemRandomNumberGenerator()
        var disagreements = 0
        for i in 0..<50_000 {
            let v: Double
            switch i % 4 {
            case 0: v = Double(bitPattern: rng.next() & 0x7FEF_FFFF_FFFF_FFFF) // any finite positive
            case 1: v = Double.random(in: 0.001...10_000, using: &rng)
            case 2: v = (Double.random(in: 0...1_000_000, using: &rng) * 20).rounded() / 20 // stroke grid
            default: v = Double(Int.random(in: 1...1_000_000, using: &rng)) / 100
            }
            guard v > 0 else { continue }
            let text = CanonicalJSON.number(v)
            XCTAssertEqual(Double(text), v, text)
            if v.rounded() != v { XCTAssertEqual(text, CanonicalJSON.laidOut(v)) }
            let a = CanonicalJSON.digits(v), b = CanonicalJSON.digitsByPrecisionSearch(v)
            if a.digits != b.digits || a.n != b.n {
                // Only allowed when both have the same length (a closer candidate at a binade boundary).
                XCTAssertLessThanOrEqual(a.digits.count, b.digits.count, "\(v)")
                disagreements += 1
            }
        }
        XCTAssertLessThan(disagreements, 5)
    }
}
