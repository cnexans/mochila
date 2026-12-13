import Foundation
import CoreGraphics
import CoreText
@_spi(Lecturas) import LibretaCore

/// «Notas como PDF» (D37, `lecturas export --notes-pdf`): the book's sheets (all, or the chosen ones) in page order,
/// each with its reference, drawn by LibretaCore's PDF exporter. The pages are the sheet package (`LibretaPackage`)
/// imported into a scratch store under `tmp/`, so the PDF shows exactly what Libreta receives.
public enum NotesPDF {
    @discardableResult
    public static func write(_ library: Library, bookId: String, sheets: [String]? = nil, to url: URL,
                             textDrawer: TextBoxDrawing? = TextBoxDrawers.standard ?? PlainTextBoxDrawer()) throws -> ExportedPackage {
        let book = try library.requireBook(bookId)
        let scope: LibretaPackage.Scope = sheets.map { .sheets($0) } ?? .changed
        let time = library.now()
        let package = try LibretaPackage.sheetPackage(library, book: book, scope: scope, sendId: "pdf", time: time)
        let dir = try library.location.makeTemporaryDirectory(prefix: "notes-pdf")
        defer { try? FileManager.default.removeItem(at: dir) }
        let scratch = try LibretaStore(home: dir, clock: LibretaClock { time })
        let imported = try scratch.importNotebook(package.data)
        let data = try PDFExporter.export(store: scratch, notebookId: imported.notebook.id, textDrawer: textDrawer)
        try LibretaPackage.writeAtomically(data, to: url)
        return ExportedPackage(url: url, bytes: Int64(data.count), sha256: Hashing.sha256(data), items: package.items.count)
    }
}

/// A plain-text CoreText drawer for sheet text boxes and labels (sheets have no Markdown, formulas or images), used
/// when the process has no drawer installed (the CLI). The apps install their own.
public struct PlainTextBoxDrawer: TextBoxDrawing {
    public init() {}

    static func font(_ f: TextFont, size: Double, weight: Int = 400) -> CTFont {
        let name: String
        switch f {
        case .serif: name = "Times New Roman"
        case .mono: name = "Menlo"
        case .hand: name = "Caveat"
        case .system: name = weight >= 600 ? "Helvetica Neue Bold" : "Helvetica Neue"
        }
        return CTFontCreateWithName(name as CFString, CGFloat(size), nil)
    }

    static func attributed(_ text: String, font: CTFont, color: RGBAColor, align: CTTextAlignment) -> NSAttributedString {
        var alignment = align
        let setting = withUnsafeBytes(of: &alignment) { raw in
            CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: raw.baseAddress!)
        }
        let style = [setting].withUnsafeBufferPointer { CTParagraphStyleCreate($0.baseAddress!, 1) }
        let cg = CGColor(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255, alpha: Double(color.a) / 255)
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cg,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ])
    }

    static func drawFrame(_ text: NSAttributedString, frame: Rect, in ctx: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: frame.w, height: .greatestFiniteMagnitude), nil)
        let height = max(frame.h, ceil(fit.height) + 2)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: frame.w, height: height), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.translateBy(x: frame.x, y: frame.y + height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
    }

    public func draw(_ item: TextBoxItem, in context: CGContext, renderer: CGDisplayListRenderer) {
        let d = item.data
        guard d.frame.w > 0 else { return }
        let align: CTTextAlignment = d.align == .center ? .center : d.align == .right ? .right : d.align == .justify ? .justified : .left
        let color = RGBAColor(hex: d.color) ?? RGBAColor(r: 28, g: 28, b: 30)
        Self.drawFrame(Self.attributed(d.markdown, font: Self.font(d.font, size: d.size), color: color, align: align), frame: d.frame, in: context)
    }

    public func drawLabel(_ text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int, in context: CGContext) {
        Self.drawFrame(Self.attributed(text, font: Self.font(.system, size: size, weight: weight), color: color, align: .center), frame: frame, in: context)
    }
}
