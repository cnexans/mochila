import Foundation
import CoreGraphics
import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Conformance of the reader additions A3–A6 (docs/SPEC.md «Core additions for Lecturas»): `pdf.positioned`,
/// `pdf.outline`, `pdf.links`, `pdf.labels` over `conformance/pdf/files/reader-*.pdf` (written from the builders
/// below when recording and missing, then committed), run by `ConformanceTests.testRenderParts` through
/// `RenderConformance`. Lecturas consumes these APIs and does not re-pin their outputs.
enum LecturasReaderConformance {
    typealias T = LecturasReaderAdditionsTests
    typealias W = LecturasAdditionsTests

    /// The A3 fixtures of the SPEC's list plus the navigation document of A4–A6.
    static let fixtures: [(String, () -> Data)] = [
        ("reader-helvetica.pdf", { T.page("BT /F1 12 Tf 72 700 Td (Hola mundo) Tj ET", resources: T.helvetica) }),
        ("reader-truetype.pdf", {
            let font = "<< /Type /Font /Subtype /TrueType /BaseFont /Foo /FirstChar 32 /LastChar 66 /Widths [250 \(Array(repeating: "0", count: 32).joined(separator: " ")) 500 600] /FontDescriptor << /Type /FontDescriptor /Ascent 900 /Descent -300 >> >>"
            return T.page("BT /F1 10 Tf 1 Tc 2 Tw 100 500 Td (A B) Tj ET", resources: "<< /Font << /F1 \(font) >> >>")
        }),
        ("reader-cid.pdf", {
            let cmap = "begincmap\n1 begincodespacerange <0000> <FFFF> endcodespacerange\n3 beginbfchar <0001> <00660069> <0002> <FB01> <0003> <D834DD1E> endbfchar\nendcmap"
            let font = "<< /Type /Font /Subtype /Type0 /BaseFont /X /Encoding /Identity-H /DescendantFonts [<< /Type /Font /Subtype /CIDFontType2 /BaseFont /X /DW 1000 /W [1 [600] 2 [600]] >>] /ToUnicode 5 0 R >>"
            return T.page("BT /F1 10 Tf 100 700 Td <000100020003> Tj ET", resources: "<< /Font << /F1 \(font) >> >>", extraObjects: [W.stream("", cmap)])
        }),
        ("reader-type3.pdf", {
            let font = "<< /Type /Font /Subtype /Type3 /FontBBox [0 -100 1000 900] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << >> /Encoding << /Differences [65 /A] >> /FirstChar 65 /LastChar 65 /Widths [700] /Resources << >> >>"
            return T.page("BT /F1 10 Tf 100 700 Td (A) Tj ET", resources: "<< /Font << /F1 \(font) >> >>")
        }),
        ("reader-rotate90.pdf", { T.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: T.helvetica, extraPage: "/Rotate 90") }),
        ("reader-rotate180.pdf", { T.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: T.helvetica, extraPage: "/Rotate 180") }),
        ("reader-rotate270.pdf", { T.page("BT /F1 12 Tf 72 700 Td (Hi) Tj ET", resources: T.helvetica, extraPage: "/Rotate 270") }),
        ("reader-cropped.pdf", { T.page("BT /F1 10 Tf 150 450 Td (x) Tj ET", resources: T.helvetica, extraPage: "/CropBox [100 100 400 500]") }),
        ("reader-form.pdf", {
            let form = W.stream("/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Matrix [2 0 0 2 10 0] /Resources \(T.helvetica)",
                                "BT /F1 10 Tf 50 300 Td (A) Tj 5 Ts (B) Tj ET")
            return T.page("q 1 0 0 1 0 100 cm /Fm1 Do Q BT /F1 10 Tf 50 50 Td 50 Tz (AA) Tj ET",
                          resources: "<< /XObject << /Fm1 5 0 R >> /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >>",
                          extraObjects: [form])
        }),
        ("reader-vertical.pdf", {
            let cmap = "begincmap\n1 begincodespacerange <0000> <FFFF> endcodespacerange\n2 beginbfchar <0001> <65E5> <0002> <672C> endbfchar\nendcmap"
            let font = "<< /Type /Font /Subtype /Type0 /BaseFont /V /Encoding /Identity-V /DescendantFonts [<< /Type /Font /Subtype /CIDFontType0 /BaseFont /V /DW 1000 >>] /ToUnicode 5 0 R >>"
            return T.page("BT /F1 10 Tf 300 700 Td <00010002> Tj ET", resources: "<< /Font << /F1 \(font) >> >>", extraObjects: [W.stream("", cmap)])
        }),
        ("reader-lines.pdf", {
            T.page("BT /F1 12 Tf 72 700 Td (Uno) Tj 0 -20 Td (Dos) Tj ET BT /F1 12 Tf 72 600 Td [(A) -400 (B)] TJ ET", resources: T.helvetica)
        }),
        ("reader-navigation.pdf", { T.navigation }),
    ]

    static func generateIfMissing(root: URL) throws {
        let dir = root.appendingPathComponent("pdf/files", isDirectory: true)
        for (name, make) in fixtures {
            let url = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { try make().write(to: url) }
        }
    }

    static func document(_ input: JSONValue, root: URL) throws -> CGPDFDocument {
        if ConformanceTests.recording { try generateIfMissing(root: root) }
        let url = root.appendingPathComponent(input["file"]?.stringValue ?? "")
        return try PDFImporter.open(Data(contentsOf: url), limits: .libreta)
    }

    static func outlineJSON(_ e: PDFOutlineEntry) -> JSONValue { e.json }

    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        case "pdf.positioned":
            let d = try document(input, root: root)
            return PDFTextExtractor.session(document: d, limits: .lecturas).positioned(input["page"]?.intValue ?? 0).json
        case "pdf.outline":
            return .array(PDFOutline.read(document: try document(input, root: root)).map(outlineJSON))
        case "pdf.links":
            return .array(PDFLinks.read(document: try document(input, root: root), pageIndex: input["page"]?.intValue ?? 0).map(\.json))
        case "pdf.labels":
            let d = try document(input, root: root)
            let r = PDFPageLabels.read(document: d)
            return .object(["ranges": .array(r.map(\.json)),
                            "labels": .array((0..<d.numberOfPages).map { PDFPageLabels.label(r, pageIndex: $0).map(JSONValue.string) ?? .null })])
        case "pdf.metadata":
            return PDFMetadata.read(document: try document(input, root: root)).json
        case "pdf.facts":
            return PDFPageFacts.facts(document: try document(input, root: root), pageIndex: input["page"]?.intValue ?? 0).json
        case "pdf.session":
            let d = try document(input, root: root)
            let s = PDFTextExtractor.session(document: d, limits: input["limits"]?.stringValue == "lecturas" ? .lecturas : .libreta)
            return .object(["pageCount": .int(s.pageCount), "pages": .array((0..<s.pageCount).map { .string(s.text($0)) })])
        case "pdf.roman":
            return .string(PDFPageLabels.roman(input["n"]?.intValue ?? 0))
        case "pdf.letters":
            return .string(PDFPageLabels.letters(input["n"]?.intValue ?? 0))
        default:
            return try ObjectIndexConformance.run(fn, input, root: root)
        }
    }
}
