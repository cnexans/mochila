import XCTest
import Foundation
import CoreGraphics
import CoreText
import PDFKit
@_spi(Lecturas) import LibretaCore

/// A3–A6 of docs/SPEC.md «Core additions for Lecturas» (Swift side): positioned text, outline, links, page labels.
/// The Kotlin port follows the rules written in docs/CORE_API.md «Additions for Lecturas»; these tests pin the Swift
/// numbers it must reproduce.
final class LecturasReaderAdditionsTests: XCTestCase {
    typealias W = LecturasAdditionsTests

    static func doc(_ data: Data) throws -> CGPDFDocument { try PDFImporter.open(data, limits: .libreta) }

    static func page(_ content: String, resources: String, mediaBox: String = "[0 0 600 800]", extraPage: String = "",
                     extraObjects: [String] = []) -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox \(mediaBox) /Resources \(resources) /Contents 4 0 R \(extraPage) >>",
            W.stream("", content),
        ] + extraObjects
        return W.pdf(objects: objects)
    }

    static let helvetica = "<< /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>"

    func positioned(_ data: Data, _ index: Int = 0) throws -> PositionedPageText {
        let d = try Self.doc(data)
        let s = PDFTextExtractor.session(document: d, limits: .lecturas)
        let p = s.positioned(index)
        XCTAssertEqual(p.text, s.text(index))
        XCTAssertEqual(p.quads.count, p.text.utf16.count)
        return p
    }

    // MARK: A3 geometry

    func testHelveticaWithoutWidthsUsesAFM() throws {
        let p = try positioned(Self.page("BT /F1 12 Tf 72 700 Td (Hola) Tj ET", resources: Self.helvetica))
        XCTAssertEqual(p.text, "Hola")
        // H = 722/1000 em, baseline y 700 → displayed 100, box 0.8 / −0.2 em.
        XCTAssertEqual(p.quads[0], [72, 102.4, 80.66, 102.4, 80.66, 90.4, 72, 90.4])
        // o = 556: starts where H ends.
        XCTAssertEqual(p.quads[1]?[0], 80.66)
        XCTAssertEqual(p.quads[1]?[2], 87.34)
    }

    func testTrueTypeWidthsDescriptorBoxAndSpacing() throws {
        let font = "<< /Type /Font /Subtype /TrueType /BaseFont /Foo /FirstChar 32 /LastChar 66 /Widths [250 \(Array(repeating: "0", count: 32).joined(separator: " ")) 500 600] /FontDescriptor << /Type /FontDescriptor /Ascent 900 /Descent -300 >> >>"
        // Tc 1, Tw 2: «A B» → A (500), space (250 + Tc + Tw), B.
        let p = try positioned(Self.page("BT /F1 10 Tf 1 Tc 2 Tw 100 500 Td (A B) Tj ET", resources: "<< /Font << /F1 \(font) >> >>"))
        XCTAssertEqual(p.text, "A B")
        XCTAssertEqual(p.quads[0], [100, 303, 105, 303, 105, 291, 100, 291])
        // Space starts after A (5) + Tc (1) = 106; B after space (2.5 + 1 + 2) = 111.5.
        XCTAssertEqual(p.quads[1]?[0], 106)
        XCTAssertEqual(p.quads[2]?[0], 111.5)
        XCTAssertEqual(p.quads[2]?[2], 117.5)
    }

    func testRotatedPage() throws {
        let p = try positioned(Self.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: Self.helvetica, extraPage: "/Rotate 90"))
        // Rotate 90: X = y, Y = x. Lower-left (72, 697.6) → (697.6, 72); advancing along +Y.
        XCTAssertEqual(p.quads[0], [697.6, 72, 697.6, 80.66, 709.6, 80.66, 709.6, 72])
        let r270 = try positioned(Self.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: Self.helvetica, extraPage: "/Rotate 270"))
        XCTAssertEqual(r270.quads[0], [102.4, 528, 102.4, 519.34, 90.4, 519.34, 90.4, 528])
        let r180 = try positioned(Self.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: Self.helvetica, extraPage: "/Rotate 180"))
        XCTAssertEqual(r180.quads[0], [528, 697.6, 519.34, 697.6, 519.34, 709.6, 528, 709.6])
    }

    func testCropBoxOrigin() throws {
        let p = try positioned(Self.page("BT /F1 10 Tf 150 450 Td (x) Tj ET", resources: Self.helvetica, extraPage: "/CropBox [100 100 400 500]"))
        // x = 150 − 100; baseline 450 → 500 − 450 = 50.
        XCTAssertEqual(p.quads[0]?[0], 50)
        XCTAssertEqual(p.quads[0]?[1], 52)
    }

    func testScaledFormXObjectRiseAndHorizontalScale() throws {
        let form = W.stream("/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Matrix [2 0 0 2 10 0] /Resources \(Self.helvetica)",
                            "BT /F1 10 Tf 50 300 Td (A) Tj 5 Ts (B) Tj ET")
        let p = try positioned(Self.page("q 1 0 0 1 0 100 cm /Fm1 Do Q BT /F1 10 Tf 50 % \n 50 Td 50 Tz (AA) Tj ET",
                                         resources: "<< /XObject << /Fm1 5 0 R >> /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>",
                                         extraObjects: [form]))
        XCTAssertEqual(p.text.components(separatedBy: "\n").first, "AB")
        // Form: (50, 300) → ×2 + (10, 0) → (110, 600) → cm (0, 100) → (110, 700); displayed y 100; size 20.
        XCTAssertEqual(p.quads[0], [110, 104, 123.34, 104, 123.34, 84, 110, 84])
        // B after A with rise 5 (×2 = 10 points up).
        XCTAssertEqual(p.quads[1]?[1], 94)
        // Tz 50 %: A is 6.67 × 0.5 wide.
        let lastA = p.quads[p.quads.count - 1]!
        XCTAssertEqual(lastA[2] - lastA[0], 3.34, accuracy: 0.011)
    }

    func testLigatureAndAstralScalars() throws {
        // A Type0 Identity-H font whose ToUnicode maps code 1 to «fi» (two scalars), code 2 to U+FB01, code 3 to 𝄞.
        let cmap = "begincmap\n1 begincodespacerange <0000> <FFFF> endcodespacerange\n3 beginbfchar <0001> <00660069> <0002> <FB01> <0003> <D834DD1E> endbfchar\nendcmap"
        let font = "<< /Type /Font /Subtype /Type0 /BaseFont /X /Encoding /Identity-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType2 /BaseFont /X /DW 1000 /W [1 [600] 2 [600]] >>] /ToUnicode 5 0 R >>"
        let p = try positioned(Self.page("BT /F1 10 Tf 100 700 Td <000100020003> Tj ET", resources: "<< /Font << /F1 \(font) >> >>",
                                         extraObjects: [W.stream("", cmap)]))
        XCTAssertEqual(p.text, "fifi𝄞")
        // Code 1: 6 pt split in two scalars of 3 pt.
        XCTAssertEqual(p.quads[0]?[0], 100); XCTAssertEqual(p.quads[0]?[2], 103)
        XCTAssertEqual(p.quads[1]?[0], 103); XCTAssertEqual(p.quads[1]?[2], 106)
        // Code 2: U+FB01 spelled out by clean, its quad split along the baseline.
        XCTAssertEqual(p.quads[2]?[0], 106); XCTAssertEqual(p.quads[3]?[2], 112)
        // 𝄞: one scalar, two UTF-16 units, the same quad (DW 1000).
        XCTAssertEqual(p.quads[4], p.quads[5])
        XCTAssertEqual(p.quads[4]?[0], 112); XCTAssertEqual(p.quads[4]?[2], 122)
    }

    func testVerticalFont() throws {
        let cmap = "begincmap\n1 begincodespacerange <0000> <FFFF> endcodespacerange\n2 beginbfchar <0001> <65E5> <0002> <672C> endbfchar\nendcmap"
        let font = "<< /Type /Font /Subtype /Type0 /BaseFont /V /Encoding /Identity-V /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0 /BaseFont /V /DW 1000 >>] /ToUnicode 5 0 R >>"
        let p = try positioned(Self.page("BT /F1 10 Tf 300 700 Td <00010002> Tj ET", resources: "<< /Font << /F1 \(font) >> >>",
                                         extraObjects: [W.stream("", cmap)]))
        XCTAssertEqual(p.text, "日本")
        // x ∈ [295, 305]; first glyph y ∈ [700 − 1.2, 700 + 8.8] user → displayed [91.2, 101.2]; the second 10 lower.
        XCTAssertEqual(p.quads[0], [295, 101.2, 305, 101.2, 305, 91.2, 295, 91.2])
        XCTAssertEqual(p.quads[1]?[1], 111.2)
    }

    func testType3FontMatrix() throws {
        let font = "<< /Type /Font /Subtype /Type3 /FontBBox [0 -100 1000 900] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << >> /Encoding << /Differences [65 /A] >> /FirstChar 65 /LastChar 65 /Widths [700] /Resources << >> >>"
        let p = try positioned(Self.page("BT /F1 10 Tf 100 700 Td (A) Tj ET", resources: "<< /Font << /F1 \(font) >> >>"))
        XCTAssertEqual(p.text, "A")
        XCTAssertEqual(p.quads[0], [100, 101, 107, 101, 107, 91, 100, 91])
    }

    func testInsertedUnitsHaveNoQuad() throws {
        let p = try positioned(Self.page("BT /F1 12 Tf 72 700 Td (Uno) Tj 0 -20 Td (Dos) Tj ET BT /F1 12 Tf 72 600 Td [(A) -400 (B)] TJ ET",
                                         resources: Self.helvetica))
        XCTAssertEqual(p.text, "Uno\nDos\nA B")
        XCTAssertNil(p.quads[3])
        XCTAssertNil(p.quads[p.text.utf16.count - 2])
        XCTAssertNotNil(p.quads[p.text.utf16.count - 1])
    }

    /// The invariant over Libreta's PDF corpus: positioned text equals the session text, one quad per unit.
    func testInvariantOverCorpus() throws {
        let dir = ConformanceTests.root.appendingPathComponent("pdf/files")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }.sorted()
        XCTAssertFalse(files.isEmpty)
        var pages = 0
        for f in files {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(f)), let d = try? Self.doc(data) else { continue }
            let s = PDFTextExtractor.session(document: d, limits: .lecturas)
            for i in 0..<min(d.numberOfPages, 50) {
                let p = s.positioned(i)
                XCTAssertEqual(p.text, s.text(i), "\(f) p. \(i + 1)")
                XCTAssertEqual(p.quads.count, p.text.utf16.count, "\(f) p. \(i + 1)")
                pages += 1
            }
        }
        XCTAssertGreaterThan(pages, 10)
    }

    /// Geometry oracle (A3): a PDF drawn by CoreText (Helvetica, Times, Georgia). For ≥ 99 % of the glyphs PDFKit's
    /// `characterBounds` centre is within 1 pt of ours horizontally and inside our box vertically; for ≥ 90 % both
    /// horizontal edges agree within 1 pt (PDFKit's boxes are ink-like for punctuation and old-style figures).
    func testPDFKitGeometryOracle() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return XCTFail("contexto") }
        let lines = ["Lecturas guarda su propia copia del libro.", "El original queda donde está: Física, año 2026.",
                     "WAVE office fine flow — «comillas» y números 1234567890."]
        ctx.beginPDFPage(nil)
        for (i, fontName) in ["Helvetica", "Times-Roman", "Georgia"].enumerated() {
            let font = CTFontCreateWithName(fontName as CFString, 14, nil)
            let attr = NSAttributedString(string: lines[i], attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 60, y: 760 - CGFloat(i) * 40)
            CTLineDraw(line, ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        let pdfData = data as Data
        let ours = try positioned(pdfData)
        guard let kit = PDFDocument(data: pdfData)?.page(at: 0), let kitString = kit.string else { return XCTFail("PDFKit") }
        let pageHeight = kit.bounds(for: .cropBox).height
        // Each of our glyphs is looked up in PDFKit by its centre.
        let ourUnits = Array(ours.text.utf16), kitUnits = Array(kitString.utf16)
        var compared = 0, good = 0, extents = 0
        for (i, u) in ourUnits.enumerated() {
            guard let q = ours.quads[i], u != 32, u != 10 else { continue }
            let xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]]
            let cx = (xs.min()! + xs.max()!) / 2, cy = (ys.min()! + ys.max()!) / 2
            let j = kit.characterIndex(at: CGPoint(x: cx, y: Double(pageHeight) - cy))
            // PDFKit's index space can be one ahead of its `string` after a line break, so the box found at our glyph's
            // centre is the alignment (no character comparison).
            guard j >= 0, j < kitUnits.count else { continue }
            let b = kit.characterBounds(at: j)
            guard b.width > 0 else { continue }
            compared += 1
            let kitMidX = Double(b.midX), kitMidY = Double(pageHeight - b.midY)
            // Same glyph, consistent geometry: centres within 1 pt horizontally and PDFKit's centre inside our box
            // vertically; PDFKit reports ink-like bounds for punctuation and old-style figures, so the extents are only
            // required to agree within 1 pt for most glyphs.
            let okCentre = abs(cx - kitMidX) <= 1 && kitMidY >= ys.min()! && kitMidY <= ys.max()!
            let okExtent = abs(xs.min()! - Double(b.minX)) <= 1 && abs(xs.max()! - Double(b.maxX)) <= 1
            if okCentre { good += 1 }
            if okExtent { extents += 1 }
            if (!okCentre || !okExtent) && ProcessInfo.processInfo.environment["ORACLE_DEBUG"] != nil {
                print("ORACLE", Character(Unicode.Scalar(u)!), xs.min()!, xs.max()!, cy, "kit", b.minX, b.maxX, kitMidY)
            }
        }
        XCTAssertGreaterThan(compared, 100)
        XCTAssertGreaterThanOrEqual(Double(good) / Double(compared), 0.99, "\(good) de \(compared)")
        XCTAssertGreaterThanOrEqual(Double(extents) / Double(compared), 0.9, "\(extents) de \(compared)")
    }

    // MARK: A4 outline, A5 links, A6 labels

    static let navigation: Data = {
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R /Names << /Dests 20 0 R >> /Dests << /viejo [5 0 R /Fit] >> /PageLabels << /Nums [0 << /S /r >> 2 << /S /D >> 3 << /S /A /P (Ap-) /St 27 >>] >> >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /Count 4 /MediaBox [0 0 600 800] >>",
        ]
        let annots = "/Annots [<< /Type /Annot /Subtype /Link /Rect [100 700 200 720] /Dest [5 0 R /XYZ 50 600 0] >> << /Subtype /Link /Rect [100 650 300 670] /A << /S /URI /URI (https://example.org/a) >> >> << /Subtype /Link /Rect [0 0 10 10] /A << /S /Named /N /NextPage >> >> << /Subtype /Link /Rect [0 0 10 10] /A << /S /Launch /F (x) >> >> << /Subtype /Text /Rect [0 0 1 1] >>]"
        for i in 0..<4 {
            objects.append("<< /Type /Page /Parent 2 0 R /Resources << /Font << /F1 7 0 R >> >> /Contents 8 0 R \(i == 0 ? annots : "") >>")
        }
        objects.append(font)                                                           // 7
        objects.append(W.stream("", "BT /F1 12 Tf 72 700 Td (p) Tj ET"))              // 8
        objects.append("<< >>")                                                        // 9
        objects.append("<< /Type /Outlines /First 11 0 R /Last 14 0 R >>")             // 10
        objects.append("<< /Title (Parte 1) /Parent 10 0 R /Next 14 0 R /First 12 0 R /Dest [3 0 R /XYZ null 700 null] >>")   // 11
        objects.append("<< /Title (Cap\\355tulo 1) /Parent 11 0 R /Next 13 0 R /First 15 0 R /Dest (cap1) >>")                // 12
        objects.append("<< /Title (Cap\\355tulo 2) /Parent 11 0 R /A << /S /GoTo /D /viejo >> >>")                             // 13
        objects.append("<< /Title (Sin destino) /Parent 10 0 R /Next 11 0 R /Dest (nada) >>")                                  // 14 (cycle back to 11)
        objects.append("<< /Title (  Secci\\363n\n 1.1  ) /Parent 12 0 R /Dest [1 /FitH 400] >>")                              // 15
        for _ in 16...19 { objects.append("<< >>") }
        objects.append("<< /Kids [21 0 R] >>")                                         // 20
        objects.append("<< /Names [(cap1) << /D [4 0 R /Fit] >>] /Limits [(cap1) (cap1)] >>")                                  // 21
        return W.pdf(objects: objects)
    }()

    func testOutline() throws {
        let d = try Self.doc(Self.navigation)
        let o = PDFOutline.read(document: d)
        XCTAssertEqual(o.map(\.title), ["Parte 1", "Sin destino"])
        XCTAssertEqual(o[0].pageIndex, 0)
        XCTAssertEqual(o[0].point, [0, 100])
        XCTAssertEqual(o[0].children.map(\.title), ["Capítulo 1", "Capítulo 2"])
        XCTAssertEqual(o[0].children[0].pageIndex, 1)          // name tree
        XCTAssertEqual(o[0].children[1].pageIndex, 2)          // /Dests dictionary through a GoTo action
        XCTAssertEqual(o[0].children[0].children[0].title, "Sección 1.1")
        XCTAssertEqual(o[0].children[0].children[0].level, 3)
        XCTAssertEqual(o[0].children[0].children[0].pageIndex, 1)   // integer page index
        XCTAssertEqual(o[0].children[0].children[0].point, [0, 400])
        XCTAssertNil(o[1].pageIndex)
        XCTAssertEqual(PDFOutline.topLevelCount(document: d), 2)
    }

    func testOutlineDepthAndCount() throws {
        // A chain of 20 nested levels: only 16 are kept.
        var objects = ["<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 100 100] >>",
                       "<< /Type /Page /Parent 2 0 R >>", "<< /First 5 0 R >>"]
        for i in 0..<20 { objects.append("<< /Title (L\(i + 1)) \(i < 19 ? "/First \(6 + i) 0 R" : "") /Dest [3 0 R /Fit] >>") }
        let d = try Self.doc(W.pdf(objects: objects))
        var level = PDFOutline.read(document: d)
        var depth = 0
        while let e = level.first { depth = e.level; level = e.children }
        XCTAssertEqual(depth, 16)
    }

    func testLinks() throws {
        let d = try Self.doc(Self.navigation)
        let links = PDFLinks.read(document: d, pageIndex: 0)
        XCTAssertEqual(links.count, 4)
        XCTAssertEqual(links[0].rect, [100, 80, 100, 20])
        XCTAssertEqual(links[0].target, .page(PDFDestination(pageIndex: 2, point: [50, 200])))
        XCTAssertEqual(links[1].target, .uri("https://example.org/a"))
        XCTAssertEqual(links[2].target, .page(PDFDestination(pageIndex: 1, point: nil)))
        XCTAssertEqual(links[3].target, .unsupported)
        XCTAssertEqual(PDFLinks.read(document: d, pageIndex: 1), [])
    }

    func testPageLabels() throws {
        let d = try Self.doc(Self.navigation)
        let r = PDFPageLabels.read(document: d)
        XCTAssertEqual(r.map(\.startIndex), [0, 2, 3])
        XCTAssertEqual((0..<4).map { PDFPageLabels.label(r, pageIndex: $0) }, ["i", "ii", "1", "Ap-AA"])
        XCTAssertEqual(PDFPageLabels.roman(1994), "MCMXCIV")
        XCTAssertEqual(PDFPageLabels.roman(5000), "5000")
        XCTAssertEqual(PDFPageLabels.letters(26), "Z")
        XCTAssertEqual(PDFPageLabels.letters(53), "AAA")
        XCTAssertNil(PDFPageLabels.label([PDFPageLabelRange(startIndex: 3, style: .decimal, prefix: "", first: 1)], pageIndex: 1))
        XCTAssertEqual(PDFPageLabelRange(json: r[2].json), r[2])
    }

    func testPageLabelsCycleIsCut() throws {
        let objects = ["<< /Type /Catalog /Pages 2 0 R /PageLabels 4 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 100 100] >>",
                       "<< /Type /Page /Parent 2 0 R >>", "<< /Kids [5 0 R] >>", "<< /Kids [4 0 R] /Nums [0 << /S /R >>] >>"]
        let d = try Self.doc(W.pdf(objects: objects))
        XCTAssertEqual(PDFPageLabels.label(PDFPageLabels.read(document: d), pageIndex: 0), "I")
    }
}
