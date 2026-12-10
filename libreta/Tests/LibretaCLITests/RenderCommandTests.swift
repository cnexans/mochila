import Foundation
import CoreGraphics
import ImageIO
import LibretaCore
import PDFKit
import XCTest

/// `libreta export --pdf/--png/--jpeg`, `libreta import file.pdf`, `libreta render`.
final class RenderCommandTests: CLITestCase {
    var conformance: URL { LibretaBinary.packageRoot.appendingPathComponent("conformance") }

    func makeNotebook(_ title: String = "Física II") {
        ok("new", "notebook", title, "--template", "ruled-medium", "--paper-color", "organic", "--pages", "3")
        ok("new", "stroke", title, "--random", "5", "--seed", "7")
        ok("new", "text", title, "## Leyes de Newton\n\nLa energía $E = mc^2$ es básica.\n\n$$\\int_0^1 x\\,dx$$",
           "--page", "1", "--at", "72,200", "--width", "400", "--height", "200")
    }

    func imageSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        return (props[kCGImagePropertyPixelWidth] as? Int ?? 0, props[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    func test_newText_typesetsMath() {
        makeNotebook()
        let list = ok("render", "Física II", "--items")
        let text = list["displayList"]?["layers"]?["content"]?.arrayValue?.compactMap { $0["text"] }.first
        let math = text?["data"]?["math"]?.arrayValue ?? []
        XCTAssertEqual(math.map { $0["tex"]?.stringValue }, ["E = mc^2", "\\int_0^1 x\\,dx"])
        XCTAssertEqual(math.map { $0["display"]?.boolValue }, [false, true])
    }

    func test_exportPDF_pagesAndSelectableText() throws {
        makeNotebook()
        let out = scratch.appendingPathComponent("f.pdf")
        let r = ok("export", "Física II", "--pdf", "-o", out.path)
        XCTAssertEqual(r["file"]?.stringValue.map { URL(fileURLWithPath: $0).lastPathComponent }, "f.pdf")
        let data = try Data(contentsOf: out)
        let info = try PDFImporter.inspect(data)
        XCTAssertEqual(info.pageCount, 3)
        XCTAssertEqual(info.title, "Física II")
        // Text is real text (CoreText), not pixels.
        let texts = try PDFTextExtractor.pageTexts(data: data)
        XCTAssertTrue(texts[0].contains("Leyes de Newton"), texts[0])
        XCTAssertTrue(texts[0].contains("La energía"), texts[0].debugDescription)
        XCTAssertTrue(texts[0].contains("es básica."), texts[0])
        // Formulas are vector paths: their U+FFFC placeholders never reach the PDF's text layer (what a viewer
        // copies; the core's extractor drops them, so read the layer with PDFKit).
        let layer = PDFDocument(data: data)?.page(at: 0)?.string ?? ""
        XCTAssertTrue(layer.contains("La energía"), layer.debugDescription)
        XCTAssertFalse(layer.contains("\u{FFFC}"), layer.debugDescription)

        let range = scratch.appendingPathComponent("r.pdf")
        ok("export", "Física II", "--pdf", "--pages", "2-3", "-o", range.path)
        XCTAssertEqual(try PDFImporter.inspect(Data(contentsOf: range)).pageCount, 2)
        fails(["export", "Física II", "--pdf", "--pages", "4", "-o", range.path], code: "invalid", exit: 4)
        fails(["export", "Física II", "--pdf", "--pages", "x", "-o", range.path], code: "invalid", exit: 4)
    }

    func test_exportPNGAndJPEG() throws {
        makeNotebook()
        let png = scratch.appendingPathComponent("p.png")
        ok("export", "Física II", "--png", "--page", "1", "--scale", "1", "-o", png.path)
        XCTAssertEqual(imageSize(png).map { [$0.0, $0.1] }, [595, 842])
        let jpg = scratch.appendingPathComponent("p.jpg")
        ok("export", "Física II", "--jpeg", "--page", "2", "--scale", "0.5", "-o", jpg.path)
        XCTAssertEqual(try Data(contentsOf: jpg).prefix(2), Data([0xFF, 0xD8]))
        fails(["export", "Física II", "--png", "--page", "9", "-o", png.path], code: "not_found", exit: 3)
    }

    /// Review round 6: without --pdf/--png/--jpeg/--format, `-o`'s extension picks the format (it used to write the
    /// .libreta JSON into a file named .pdf); a format that contradicts the extension is refused.
    func test_export_formatFromTheOutputExtension() throws {
        makeNotebook()
        let pdf = scratch.appendingPathComponent("libro.PDF")
        ok("export", "Física II", "-o", pdf.path)
        XCTAssertEqual(try Data(contentsOf: pdf).prefix(5), Data("%PDF-".utf8))
        XCTAssertEqual(try PDFImporter.inspect(Data(contentsOf: pdf)).pageCount, 3)
        let png = scratch.appendingPathComponent("p.png")
        ok("export", "Física II", "--page", "2", "--scale", "0.5", "-o", png.path)
        XCTAssertEqual(try Data(contentsOf: png).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        for name in ["p.jpg", "p.jpeg"] {
            let jpg = scratch.appendingPathComponent(name)
            ok("export", "Física II", "--scale", "0.5", "-o", jpg.path)
            XCTAssertEqual(try Data(contentsOf: jpg).prefix(2), Data([0xFF, 0xD8]), name)
        }
        let archive = scratch.appendingPathComponent("copia.libreta")
        ok("export", "Física II", "-o", archive.path)
        XCTAssertEqual(try JSONValue.parse(Data(contentsOf: archive))["format"]?.stringValue, "libreta")
        // Other or no extensions keep the default (.libreta).
        let other = scratch.appendingPathComponent("copia.json")
        ok("export", "Física II", "-o", other.path)
        XCTAssertEqual(try JSONValue.parse(Data(contentsOf: other))["format"]?.stringValue, "libreta")
        // Contradictions are refused and write nothing.
        let wrong = scratch.appendingPathComponent("x.pdf")
        let e = fails(["export", "Física II", "--png", "-o", wrong.path], code: "invalid", exit: 4)
        XCTAssertEqual(e["message"]?.stringValue, "El formato png no coincide con la extensión de \(wrong.path)")
        fails(["export", "Física II", "--format", "libreta", "-o", wrong.path], code: "invalid", exit: 4)
        fails(["export", "Física II", "--format", "jpg", "-o", wrong.path], code: "invalid", exit: 4)
        fails(["export", "Física II", "--format", "docx", "-o", wrong.path], code: "invalid", exit: 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrong.path))
        ok("export", "Física II", "--format", "jpg", "--scale", "0.5", "-o", scratch.appendingPathComponent("q.JPEG").path)
    }

    /// Review round 6: a formula that does not typeset is drawn as its TeX in red followed by MathJax's message, as in
    /// the apps (the CLI showed only the source); the message is real text in an exported PDF.
    func test_exportPDF_texErrorShowsMathJaxMessage() throws {
        ok("new", "notebook", "Errores")
        ok("new", "text", "Errores", "Mal: $\\foo{x}$ fin", "--page", "1", "--at", "40,40", "--width", "400", "--height", "80")
        let out = scratch.appendingPathComponent("e.pdf")
        ok("export", "Errores", "--pdf", "-o", out.path)
        let layer = PDFDocument(data: try Data(contentsOf: out))?.page(at: 0)?.string ?? ""
        XCTAssertTrue(layer.contains("$\\foo{x}$"), layer.debugDescription)
        XCTAssertTrue(layer.contains("(Undefined control sequence \\foo)"), layer.debugDescription)
        XCTAssertTrue(layer.contains("fin"), layer.debugDescription)
    }

    func test_importPDF_andErrors() throws {
        let r = ok("import", conformance.appendingPathComponent("pdf/files/latin.pdf").path)
        XCTAssertEqual(r["notebook"]?["title"]?.stringValue, "Apuntes de física")
        XCTAssertEqual(r["pageCount"]?.intValue, 2)
        let hits = ok("search", "ecuacion")
        XCTAssertFalse((hits.arrayValue ?? hits["hits"]?.arrayValue ?? []).isEmpty, "\(hits)")
        let e = fails(["import", conformance.appendingPathComponent("pdf/files/encrypted.pdf").path], code: "invalid", exit: 4)
        XCTAssertEqual(e["message"]?.stringValue, "El PDF está protegido con contraseña")
        fails(["import", conformance.appendingPathComponent("pdf/files/pages-2001.pdf").path], code: "invalid", exit: 4)
        fails(["import", conformance.appendingPathComponent("pdf/files/not-a-pdf.pdf").path], code: "invalid", exit: 4)
        XCTAssertEqual(ok("list").arrayValue?.count ?? ok("list")["notebooks"]?.arrayValue?.count, 1)
    }

    func test_render_pageCoverAndJSON() throws {
        makeNotebook()
        let summary = ok("render", "Física II", "--page", "2")
        XCTAssertEqual(summary["width"]?.doubleValue, 595.28)
        XCTAssertEqual(summary["background"]?.stringValue, "#F5EFE0FF")
        XCTAssertNil(summary["displayList"])
        let png = scratch.appendingPathComponent("page.png")
        let r = ok("render", "Física II", "-o", png.path, "--scale", "1")
        XCTAssertEqual(r["width"]?.intValue, 595)
        let cover = scratch.appendingPathComponent("cover.png")
        ok("render", "Física II", "--cover", "--cover-width", "100", "--scale", "2", "-o", cover.path)
        XCTAssertEqual(imageSize(cover)?.0, 200)
        fails(["render", "Física II", "--page", "0"], code: "not_found", exit: 3)
    }

    /// Golden images of `libreta render --png` (CoreText text, MathJax math, covers): Tests/Golden/cli, written when
    /// missing or with LIBRETA_GOLDEN_RECORD=1; mean channel difference below 2 (fonts may hint differently across
    /// macOS versions) and at most 1 % of channels off by more than 64.
    func test_render_goldenImages() throws {
        ok("new", "notebook", "Golden", "--template", "grid-5", "--paper-color", "white", "--cover", "waves")
        ok("new", "text", "Golden", "# Título\n\n**Negrita**, *cursiva* y `código`.\n\n- uno\n- [x] hecho\n\n$$\\frac{a}{b} + \\sqrt{x}$$",
           "--page", "1", "--at", "40,40", "--width", "300", "--height", "260")
        ok("new", "stroke", "Golden", "--random", "3", "--seed", "11")
        let dir = LibretaBinary.packageRoot.appendingPathComponent("Tests/Golden/cli", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = ProcessInfo.processInfo.environment["LIBRETA_GOLDEN_RECORD"] == "1"
        for (name, args) in [("page", ["--scale", "1"]), ("cover", ["--cover", "--scale", "2"])] {
            let out = scratch.appendingPathComponent("\(name).png")
            ok(["render", "Golden", "-o", out.path] + args)
            let golden = dir.appendingPathComponent("\(name).png")
            if record || !FileManager.default.fileExists(atPath: golden.path) {
                try? FileManager.default.removeItem(at: golden)
                try FileManager.default.copyItem(at: out, to: golden)
                continue
            }
            let a = try pixels(out), b = try pixels(golden)
            XCTAssertEqual(a.count, b.count, name)
            guard a.count == b.count else { continue }
            var total = 0, off = 0
            for i in 0..<a.count {
                let d = abs(Int(a[i]) - Int(b[i]))
                total += d
                if d > 64 { off += 1 }
            }
            XCTAssertLessThan(Double(total) / Double(a.count), 2, name)
            XCTAssertLessThan(Double(off) / Double(a.count), 0.01, name)
        }
    }

    @discardableResult
    func ok(_ args: [String], file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        let r = run(args + ["--json"])
        XCTAssertEqual(r.status, 0, "libreta \(args.joined(separator: " ")): \(r.stderr)", file: file, line: line)
        return r.json
    }

    func pixels(_ url: URL) throws -> [UInt8] {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        out.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }
}
