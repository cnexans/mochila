import XCTest
import Foundation
import CoreGraphics
import ImageIO
@_spi(Lecturas) @testable import LibretaCore

/// Paper geometry, covers, page display lists and the CoreGraphics renderer (pixels).
final class RenderTests: LibretaTestCase {
    func paper(_ t: PaperTemplate, color: PaperColor = .white, size: PaperSize = .a4, orientation: PaperOrientation = .portrait,
               margin: Bool = false) -> PaperSpec {
        PaperSpec(template: t, color: color, size: size, orientation: orientation, margin: margin)
    }

    // MARK: Paper

    func test_paper_allCombinationsAreWellFormed() {
        var count = 0
        for t in PaperTemplate.allCases {
            for c in PaperColor.allCases {
                for s in PaperSize.standard {
                    for o in PaperOrientation.allCases {
                        for margin in [false, true] {
                            let spec = paper(t, color: c, size: s, orientation: o, margin: margin)
                            let layout = PaperGeometry.layout(for: spec)
                            XCTAssertEqual(layout.size, Size(width: spec.width, height: spec.height))
                            for l in layout.lines {
                                for p in [l.from, l.to] {
                                    XCTAssertTrue((-0.001...spec.width + 0.001).contains(p.x), "\(t) \(p)")
                                    XCTAssertTrue((-0.001...spec.height + 0.001).contains(p.y), "\(t) \(p)")
                                }
                            }
                            for d in layout.dots { XCTAssertTrue((0...spec.width).contains(d.center.x)) }
                            switch t {
                            case .blank: XCTAssertTrue(layout.lines.isEmpty && layout.dots.isEmpty)
                            case .dots, .isometric: XCTAssertFalse(layout.dots.isEmpty)
                            default: XCTAssertFalse(layout.lines.isEmpty, "\(t) \(s) \(o)")
                            }
                            let hasMargin = layout.lines.contains { $0.role == .margin }
                            // Column, legal and card lines are always drawn in the margin color.
                            let ownMargin = [.flashcards, .columns2, .columns3, .legalPad].contains(t)
                            XCTAssertEqual(hasMargin, ownMargin || (margin && PaperGeometry.allowsMargin(t)), "\(t) margin \(margin)")
                            count += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(count, 1024)
    }

    func test_paper_ruledSpacingAndMargin() {
        let mm = 72 / 25.4
        for (t, spacing) in [(PaperTemplate.ruledNarrow, 6.0), (.ruledMedium, 7.1), (.ruledWide, 8.7)] {
            let rules = PaperGeometry.layout(for: paper(t)).lines.filter { $0.role == .rule }
            XCTAssertEqual(rules[0].from.y, 25 * mm, accuracy: 1e-9)
            XCTAssertEqual(rules[1].from.y - rules[0].from.y, spacing * mm, accuracy: 1e-9)
            XCTAssertLessThanOrEqual(rules.last!.from.y, PaperSpec.default.height - 12 * mm)
        }
        let margin = PaperGeometry.layout(for: paper(.ruledMedium, margin: true)).lines.first { $0.role == .margin }!
        XCTAssertEqual(margin.from.x, 25 * mm, accuracy: 1e-9)
    }

    /// The pickers' sections hold every template once.
    func test_paper_groupsCoverEveryTemplateOnce() {
        let grouped = PaperGroup.allCases.flatMap(\.templates)
        XCTAssertEqual(grouped.count, PaperTemplate.allCases.count)
        XCTAssertEqual(Set(grouped), Set(PaperTemplate.allCases))
        XCTAssertEqual(PaperTemplate.allCases.filter(\.isSecondGeneration), [.flashcards, .columns2, .columns3, .legalPad, .calligraphy, .guitarTab])
    }

    func test_paper_secondGenerationGeometry() {
        let mm = 72 / 25.4
        func lines(_ t: PaperTemplate, _ role: PaperLineRole, _ o: PaperOrientation = .portrait, size: PaperSize = .a4) -> [PaperLine] {
            PaperGeometry.layout(for: paper(t, size: size, orientation: o)).lines.filter { $0.role == role }
        }
        // Columns and legal pad keep the rules of the ruled papers, which text snaps to, without the optional margin.
        for (t, ruled) in [(PaperTemplate.columns2, PaperTemplate.ruledMedium), (.columns3, .ruledMedium), (.legalPad, .ruledWide)] {
            XCTAssertEqual(lines(t, .rule), lines(ruled, .rule))
            XCTAssertEqual(PaperGeometry.ruleSpacing(t), PaperGeometry.ruleSpacing(ruled))
            XCTAssertFalse(PaperGeometry.allowsMargin(t))
        }
        XCTAssertEqual(lines(.columns2, .margin).map(\.from.x), [595.28 / 2])
        XCTAssertEqual(lines(.columns3, .margin).count, 2)
        XCTAssertEqual(lines(.legalPad, .margin).map { $0.from.x / mm }[0], 31.75, accuracy: 1e-9)
        XCTAssertEqual(lines(.flashcards, .margin).count, 8)
        XCTAssertEqual(lines(.flashcards, .margin, .landscape).count, 9)
        XCTAssertEqual(lines(.flashcards, .cornell).count, 4)
        // Systems never overlap, on the shortest page either.
        for size in PaperSize.standard {
            for (o, n) in [(PaperOrientation.portrait, 8), (.landscape, 5)] {
                let tab = lines(.guitarTab, .staff, o, size: size)
                XCTAssertEqual(tab.count, n * 6)
                XCTAssertGreaterThan(tab[6].from.y - tab[5].from.y, 3 * mm, "\(size) \(o)")
            }
        }
        let base = lines(.calligraphy, .cornell), waist = lines(.calligraphy, .grid)
        XCTAssertEqual(base.count, 9)
        XCTAssertEqual(base[0].from.y - waist[0].from.y, 6 * mm, accuracy: 1e-9)
    }

    /// A tile of every template has exactly the lines of the whole page that reach it.
    func test_paper_tilesMatchTheWholePage() {
        let rect = Rect(x: 120, y: 260, w: 90, h: 70)
        for t in PaperTemplate.allCases {
            let whole = PaperGeometry.layout(for: paper(t)).lines.filter { l in
                min(l.from.x, l.to.x) <= rect.maxX + 0.375 && max(l.from.x, l.to.x) >= rect.minX - 0.375
                    && min(l.from.y, l.to.y) <= rect.maxY + 0.375 && max(l.from.y, l.to.y) >= rect.minY - 0.375
            }
            XCTAssertEqual(PaperGeometry.layout(for: paper(t), visibleRect: rect).lines, whole, "\(t)")
        }
    }

    func test_paper_itemsUsePalette() {
        let spec = paper(.grid5, color: .black)
        let items = PaperGeometry.items(for: spec)
        guard case .stroke(_, let style) = items.first else { return XCTFail("expected a stroke") }
        XCTAssertEqual(style.color, PaperPalette.colors(for: .black).lines)
        XCTAssertEqual(PaperGeometry.displayList(for: spec).background, PaperPalette.colors(for: .black).paper)
        XCTAssertTrue(PaperGeometry.items(for: paper(.blank)).isEmpty)
    }

    // MARK: Covers

    func test_covers_everyDesignHasVariantsAndRenders() {
        let size = CoverRenderer.coverSize(for: .default, width: 190)
        XCTAssertEqual(size.height, 190 * PaperSpec.default.height / PaperSpec.default.width, accuracy: 1e-9)
        XCTAssertEqual(CoverDesign.vectorDesigns.count, 16)
        for d in CoverDesign.vectorDesigns {
            let variants = CoverRenderer.variants(for: d)
            XCTAssertFalse(variants.isEmpty, "\(d)")
            if !d.isClassic { XCTAssertEqual(variants.count, 4, "\(d)") }
            XCTAssertEqual(Set(variants.map(\.color)).count, variants.count)
            for v in variants {
                XCTAssertNotNil(RGBAColor(hex: v.color))
                XCTAssertFalse(v.name.isEmpty)
                let list = CoverRenderer.displayList(cover: CoverSpec(design: d, color: v.color), title: "Física II", size: size)
                XCTAssertEqual(list.size, size)
                guard case .clipped(_, let inner)? = list.layers[.content]?.first else { return XCTFail("\(d): no clip") }
                XCTAssertTrue(inner.contains { if case .label(let t, _, _, _, _) = $0 { return t == "Física II" } else { return false } })
                // Deterministic: same input, same list.
                XCTAssertEqual(list, CoverRenderer.displayList(cover: CoverSpec(design: d, color: v.color), title: "Física II", size: size))
            }
        }
    }

    func test_covers_titleHiddenAndNone() {
        let size = CoverRenderer.coverSize(for: .default, width: 190)
        let hidden = CoverRenderer.displayList(cover: CoverSpec(design: .waves, color: "#23395B", showTitle: false), title: "X", size: size)
        XCTAssertFalse(DisplayListJSON.list(hidden).description.contains("\"label\""))
        let none = CoverRenderer.displayList(cover: CoverSpec(design: .none), title: "Apuntes", size: size)
        XCTAssertEqual(none.background.a, 0)
        let labels = none.items.flatMap { item -> [DisplayItem] in if case .clipped(_, let i) = item { return i } else { return [item] } }
        XCTAssertTrue(labels.allSatisfy { if case .fill = $0 { return true }; if case .label = $0 { return true }; return false })
    }

    func test_covers_lightClassicTitlesAreDarkened() {
        for d in [CoverDesign.classicMustard, .classicPink] {
            let c = CoverRenderer.titleColor(for: CoverSpec(design: d))
            XCTAssertLessThanOrEqual(2126 * Int(c.r) + 7152 * Int(c.g) + 722 * Int(c.b), 1_000_000, "\(d)")
        }
        XCTAssertEqual(CoverRenderer.titleColor(for: CoverSpec(design: .classicGreen)), RGBAColor(hex: "#2F4A3A"))
        XCTAssertEqual(CoverRenderer.titleColor(for: CoverSpec(design: .linen, color: "#D8CBB0")), RGBAColor(hex: "#2A2A2A"))
    }

    func test_covers_aspectFillCropCentersImage() {
        let crop = CoverRenderer.aspectFillCrop(image: Size(width: 4000, height: 3000), target: Size(width: 100, height: 100))
        XCTAssertEqual(crop, Rect(x: 500, y: 0, w: 3000, h: 3000))
    }

    // MARK: Page display lists

    func test_page_layersAndExclusions() throws {
        let n = try makeNotebook(paper: paper(.ruledMedium, color: .organic))
        let p = try firstPage(n)
        let ink = try store.addElement(stroke(), pageId: p.id)
        let hl = try store.addElement(stroke(10, 300, 200, 300, tool: .highlighter, color: "#FFD60A66", width: 12), pageId: p.id)
        let tx = try store.addElement(text("hola $x$"), pageId: p.id)
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        XCTAssertEqual(list.background, PaperPalette.colors(for: .organic).paper)
        XCTAssertFalse(list.layers[DisplayLayer.paper]!.isEmpty)
        XCTAssertEqual(list.layers[.highlighter]!.count, 1)
        XCTAssertTrue(list.layers[.content]!.contains { if case .text(let t) = $0 { return t.elementId == tx.id } else { return false } })
        let without = try PageRenderer.displayList(store: store, pageId: p.id,
                                                   options: RenderOptions(includePaper: false, excludedElementIds: [ink.id, hl.id]))
        XCTAssertTrue((without.layers[.paper] ?? []).isEmpty)
        XCTAssertTrue((without.layers[.highlighter] ?? []).isEmpty)
        XCTAssertEqual(without.layers[.content]!.count, 1)
    }

    func test_page_backgroundsAndTransform() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let pdf = try store.storeAsset(data: TestImages.pdf(pages: 2), mime: "application/pdf", pageCount: 2)
        try store.setBackground(.pdf(assetId: pdf.id, pageIndex: 1), pageId: p.id)
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        XCTAssertEqual(list.layers[.background], [DisplayItem.pdfPage(assetId: pdf.id, pageIndex: 1, rect: Rect(x: 0, y: 0, w: list.size.width, h: list.size.height))])
        let scaled = DisplayListTransform.apply(.scale(2, 2), to: list, size: Size(width: list.size.width * 2, height: list.size.height * 2))
        guard case .pdfPage(_, _, let rect)? = scaled.layers[.background]?.first else { return XCTFail() }
        XCTAssertEqual(rect.w, list.size.width * 2, accuracy: 1e-9)
    }

    // MARK: CoreGraphics renderer (pixels)

    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGDisplayListRenderer.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
    }

    func assertColor(_ px: (r: Int, g: Int, b: Int, a: Int), _ hex: String, tolerance: Int = 6, _ message: String = "",
                     file: StaticString = #filePath, line: UInt = #line) {
        let c = RGBAColor(hex: hex)!
        let ok = abs(px.r - Int(c.r)) <= tolerance && abs(px.g - Int(c.g)) <= tolerance && abs(px.b - Int(c.b)) <= tolerance
        XCTAssertTrue(ok, "\(message) got \(px), expected \(hex)", file: file, line: line)
    }

    func test_cg_pagePixels() throws {
        let n = try makeNotebook(paper: paper(.ruledMedium, color: .yellow))
        let p = try firstPage(n)
        try store.addElement(stroke(100, 400, 400, 400, color: "#FF0000FF", width: 8), pageId: p.id)
        try store.addElement(stroke(100, 500, 400, 500, tool: .highlighter, color: "#0000FF80", width: 20), pageId: p.id)
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        let image = try XCTUnwrap(PageImageExporter.render(list, assets: StoreDisplayListAssets(store: store), scale: 1, textDrawer: nil))
        XCTAssertEqual(image.width, 595)
        XCTAssertEqual(image.height, 842)
        assertColor(pixel(image, 300, 30), "#FFF3C2", "paper")
        // First rule at 25 mm (70.87 pt): the line color mixes in.
        let rule = pixel(image, 300, 71)
        XCTAssertLessThan(rule.r, 250, "rule drawn")
        assertColor(pixel(image, 250, 400), "#FF0000", tolerance: 10, "ink")
        // Highlighter multiplies with the yellow paper: blue at 50 % → (255·0.5, 243·0.5, ~226).
        let h = pixel(image, 250, 500)
        XCTAssertLessThan(h.r, 160)
        XCTAssertGreaterThan(h.b, 180)
    }

    func test_cg_pdfBackgroundAndImageElement() throws {
        let n = try makeNotebook(paper: PaperSpec(template: .blank, color: .white, width: 300, height: 400))
        let p = try firstPage(n)
        let pdf = try store.storeAsset(data: TestImages.pdf(pages: 1), mime: "application/pdf", pageCount: 1)
        try store.setBackground(.pdf(assetId: pdf.id, pageIndex: 0), pageId: p.id)
        let img = try store.importImage(data: TestImages.make(width: 40, height: 40))
        try store.addElement(.image(ImageData(frame: Rect(x: 200, y: 20, w: 40, h: 40), assetId: img.id)), pageId: p.id)
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        let image = try XCTUnwrap(PageImageExporter.render(list, assets: StoreDisplayListAssets(store: store), scale: 1, textDrawer: nil))
        // TestImages.pdf fills (20,20,50,50) in PDF space (y up) → y-down 330…380.
        assertColor(pixel(image, 45, 355), "#000000", "pdf square")
        assertColor(pixel(image, 150, 200), "#FFFFFF", "paper")
        // TestImages.make: blue with a red quarter in one corner; the rest is blue.
        let center = pixel(image, 220, 30)
        XCTAssertGreaterThan(center.b, 150, "image drawn: \(center)")
    }

    func test_cg_coverPixels() {
        let size = CoverRenderer.coverSize(for: .default, width: 190)
        let list = CoverRenderer.displayList(cover: CoverSpec(design: .classicGreen, color: "#2F4A3A"), title: "", size: size)
        let image = PageImageExporter.render(list, assets: nil, scale: 2, textDrawer: nil)!
        XCTAssertEqual(image.width, 380)
        assertColor(pixel(image, 150, 400), "#2F4A3A", "cover color")
        XCTAssertEqual(pixel(image, image.width - 1, 0).a, 0, "rounded corner is clear")
        let spine = pixel(image, 5, 300)
        XCTAssertLessThan(spine.g, 0x4A, "spine shading darker")
    }

    func test_pageImageExport_pngAndJpeg() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        try store.addElement(stroke(), pageId: p.id)
        let png = try PageImageExporter.export(store: store, pageId: p.id, format: .png, scale: 1)
        let jpeg = try PageImageExporter.export(store: store, pageId: p.id, format: .jpeg, scale: 0.5)
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        let src = CGImageSourceCreateWithData(jpeg as CFData, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 298)
        // Huge scales are clamped to maxPixels.
        let list = try PageRenderer.displayList(store: store, pageId: p.id)
        let big = PageImageExporter.render(list, assets: nil, scale: 100, textDrawer: nil)!
        XCTAssertLessThanOrEqual(big.width * big.height, PageImageExporter.maxPixels + big.width + big.height + 1)
    }

    /// Golden images: papers and covers rendered at 1 px/pt compared with the PNGs of Tests/Golden/core (outside the
    /// test target, so not resources; written when missing or with LIBRETA_GOLDEN_RECORD=1): mean channel difference
    /// below 1.5 and at most 0.5 % of channels off by more than 48.
    func test_goldenImages() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Golden/core", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = ProcessInfo.processInfo.environment["LIBRETA_GOLDEN_RECORD"] == "1"
        var cases: [(String, DisplayList)] = []
        for (name, spec) in [("page-ruled-organic", paper(.ruledMedium, color: .organic, margin: true)),
                              ("page-grid10-black", paper(.grid10, color: .black)),
                              ("page-dots-a5", paper(.dots, size: .a5)),
                              ("page-cornell", paper(.cornell)),
                              ("page-staff-landscape", paper(.staff, orientation: .landscape)),
                              ("page-isometric", paper(.isometric, color: .yellow))] {
            cases.append((name, PaperGeometry.displayList(for: spec)))
        }
        let size = CoverRenderer.coverSize(for: .default, width: 190)
        for d in CoverDesign.vectorDesigns where d != .none {
            cases.append(("cover-\(d.rawValue)", CoverRenderer.displayList(cover: CoverSpec(design: d, color: CoverRenderer.defaultColor(for: d)),
                                                                          title: "", size: size)))
        }
        for (name, list) in cases {
            let image = try XCTUnwrap(PageImageExporter.render(list, assets: nil, scale: 1, textDrawer: nil))
            let url = dir.appendingPathComponent("\(name).png")
            if record || !FileManager.default.fileExists(atPath: url.path) {
                try XCTUnwrap(PageImageExporter.encode(image, format: .png)).write(to: url)
                continue
            }
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let golden = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertEqual(golden.width, image.width, name)
            XCTAssertEqual(golden.height, image.height, name)
            guard golden.width == image.width, golden.height == image.height else { continue }
            let a = rgba(image), b = rgba(golden)
            var total = 0, off = 0
            for i in 0..<a.count {
                let d = abs(Int(a[i]) - Int(b[i]))
                total += d
                if d > 48 { off += 1 }
            }
            let mean = Double(total) / Double(a.count)
            XCTAssertLessThan(mean, 1.5, "\(name): mean difference \(mean)")
            XCTAssertLessThan(Double(off) / Double(a.count), 0.005, "\(name): \(off) channels off")
        }
    }

    func rgba(_ image: CGImage) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        out.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGDisplayListRenderer.sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }
}
