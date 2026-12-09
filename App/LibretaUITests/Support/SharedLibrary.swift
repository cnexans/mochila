import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LibretaCore
import UniformTypeIdentifiers

/// A temporary Libreta library shared by the UI test runner and the app under test (never the user's library).
///
/// Layout of `root` (a fresh `mkdtemp` directory under /private/tmp, which the sandboxed runner may use thanks to
/// LibretaUITests.entitlements and the non-sandboxed app can read):
/// - `library/` — `LIBRETA_HOME` of the app and of the CLI;
/// - `files/`   — images and PDFs the app «opens» (`LIBRETA_UI_TEST_OPEN`);
/// - `exports/` — where the app «saves» (`LIBRETA_UI_TEST_SAVE_DIR`).
final class SharedLibrary {
    let root: URL
    let home: URL
    let files: URL
    let exports: URL
    private var openStore: LibretaStore?

    /// The runner's own connection (seeding and checks; the app has its own).
    var store: LibretaStore {
        guard let openStore else { preconditionFailure("the test library was already removed") }
        return openStore
    }

    init() throws {
        root = try Self.makeTemporaryDirectory()
        home = root.appendingPathComponent("library", isDirectory: true)
        files = root.appendingPathComponent("files", isDirectory: true)
        exports = root.appendingPathComponent("exports", isDirectory: true)
        for dir in [home, files, exports] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        openStore = try LibretaStore(location: LibraryLocation(root: home))
    }

    private static func makeTemporaryDirectory() throws -> URL {
        for base in ["/private/tmp", NSTemporaryDirectory()] {
            var template = Array((base as NSString).appendingPathComponent("libreta-uitests.XXXXXX").utf8CString)
            let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
                return String(cString: pointer)
            }
            if let created { return URL(fileURLWithPath: created, isDirectory: true) }
        }
        throw LibretaError(.io, "cannot create a temporary library directory")
    }

    func remove() {
        openStore = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Copies the database (and its WAL) into `directory` (failure artifacts).
    func copyDatabase(to directory: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent.hasPrefix("libreta") {
            try? FileManager.default.copyItem(at: item, to: directory.appendingPathComponent(item.lastPathComponent))
        }
    }

    // MARK: Seeding

    @discardableResult
    func makeNotebook(_ title: String, pages: Int = 1, paper: PaperSpec = .default, cover: CoverSpec = .default,
                      folderId: String? = nil) throws -> Notebook {
        let nb = try store.createNotebook(title: title, folderId: folderId, cover: cover, paper: paper)
        if pages > 1 {
            let log = try OperationLog(store: store, notebookId: nb.id, sessionId: "seed")
            for _ in 1..<pages { _ = try log.addPage(at: .end, paper: nil) }
        }
        return nb
    }

    func pages(_ notebookId: String) throws -> [Page] { try store.pages(notebookId: notebookId) }

    func elements(_ notebookId: String, page: Int) throws -> [Element] {
        try store.elements(pageId: try pages(notebookId)[page - 1].id)
    }

    /// A stroke from `a` to `b` (page points).
    @discardableResult
    func addStroke(_ notebookId: String, page: Int = 1, from a: (Double, Double), to b: (Double, Double),
                   tool: InkTool = .ballpoint, color: String = "#1C1C1EFF", width: Double = 3) throws -> Element {
        let steps = 24
        let points = (0...steps).map { i -> StrokePoint in
            let t = Double(i) / Double(steps)
            return StrokePoint(x: a.0 + (b.0 - a.0) * t, y: a.1 + (b.1 - a.1) * t, time: Double(i) * 8)
        }
        let pageId = try pages(notebookId)[page - 1].id
        return try store.addElements([.stroke(StrokeStyle(tool: tool, color: color, width: width), points: points)], pageId: pageId)[0]
    }

    @discardableResult
    func addText(_ notebookId: String, page: Int = 1, _ markdown: String, at p: (Double, Double) = (72, 72)) throws -> Element {
        let pageId = try pages(notebookId)[page - 1].id
        let data = TextData(frame: Rect(x: p.0, y: p.1, w: 300, h: 40), markdown: markdown)
        return try store.addElements([.text(data)], pageId: pageId)[0]
    }

    // MARK: Files

    /// A solid PNG in `files/`.
    func writePNG(_ name: String, width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat) = (0.85, 0.25, 0.2)) throws -> URL {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let url = files.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(dest) else { throw LibretaError(.io, "cannot write \(name)") }
        return url
    }

    /// A PDF of `pages` A4 pages with selectable text «Página N — texto de prueba».
    func writePDF(_ name: String, pages: Int) throws -> URL {
        let url = files.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw LibretaError(.io, "cannot write \(name)") }
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for i in 1...pages {
            ctx.beginPDFPage(nil)
            let text = NSAttributedString(string: "Página \(i) — fotosíntesis de prueba",
                                          attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let line = CTLineCreateWithAttributedString(text)
            ctx.textPosition = CGPoint(x: 72, y: 760)
            CTLineDraw(line, ctx)
            ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
            ctx.stroke(CGRect(x: 72, y: 100, width: 450, height: 600))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }
}
