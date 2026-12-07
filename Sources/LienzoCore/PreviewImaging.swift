import Foundation
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

/// Image work of link previews: downscaling preview images and reading PDFs (title, first text line, first page
/// rendered as an image). CoreGraphics + ImageIO only (no AppKit/UIKit), so the iPad shares it.
///
/// Bytes produced here (downscaled images, rendered pages) differ between platforms and OS versions: the
/// conformance corpus pins their mime type and pixel size, not their hash.
public enum PreviewImaging {
    /// Longest side of a stored preview image or rendered PDF page.
    public static let maxPixelSize = 1200
    /// JPEG quality of re-encoded previews.
    public static let jpegQuality = 0.85
    /// Declared pixels (width × height, read from the image's header) a preview image or icon may have: a larger one is
    /// never decoded (64 M, as `PDFBudget.maxImagePixels`). A few KB of PNG can declare 140000 × 140000 one-bit pixels, and
    /// decoding even a thumbnail of it inflates the whole image (tens of GB).
    public static let maxSourcePixels = 64 << 20

    /// True when an image of `width` × `height` declared pixels may be decoded for a preview (`maxSourcePixels`).
    public static func fitsDecodeBudget(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let (px, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && px <= maxSourcePixels
    }

    /// Size that fits `max` on the longest side, keeping the aspect ratio (each side rounded half up, at least
    /// 1); nil when the image already fits.
    public static func fittedSize(width: Int, height: Int, max: Int = maxPixelSize) -> (width: Int, height: Int)? {
        guard width > max || height > max else { return nil }
        let scale = Double(max) / Double(Swift.max(width, height))
        return (Swift.max(1, Int((Double(width) * scale).rounded())), Swift.max(1, Int((Double(height) * scale).rounded())))
    }

    /// Re-encodes an image whose longest side exceeds `maxPixelSize` at the fitted size (EXIF orientation
    /// applied): JPEG (quality 0.85) when opaque, PNG when it has alpha. Nil when it cannot be decoded or declares more
    /// than `maxSourcePixels`.
    public static func downscale(_ data: Data) -> (data: Data, mime: String, width: Int, height: Int)? {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        guard let size = AssetInspector.imageSize(of: data), fitsDecodeBudget(width: size.width, height: size.height),
              let target = fittedSize(width: size.width, height: size.height),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Swift.max(target.width, target.height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let alpha: Bool
        switch thumb.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = false
        default: alpha = true
        }
        guard let image = draw(width: target.width, height: target.height, opaque: !alpha, { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
        }), let encoded = encode(image, jpeg: !alpha) else { return nil }
        return (encoded, alpha ? "image/png" : "image/jpeg", target.width, target.height)
        #else
        return nil
        #endif
    }

    // MARK: PDF

    /// Document-info titles that are leftovers of the authoring tool, not the document's title (lowercased).
    public static let junkPDFTitles: Set<String> = [
        "untitled", "untitled document", "sin título", "sin titulo", "document", "documento", "title", "título", "titulo",
        "presentation", "powerpoint presentation", "presentación de powerpoint", "slide 1", "diapositiva 1", "none", "null",
        "unknown", "no title", "anonymous", "(anonymous)", "default",
    ]
    /// Prefixes of tool-generated titles (lowercased): `Microsoft Word - informe.docx`.
    public static let junkPDFTitlePrefixes = ["microsoft word - ", "microsoft powerpoint - ", "microsoft excel - ", "untitled-",
                                              "untitled_"]
    /// Extensions of authoring files: a title ending in one is a file name (`rfeet.qrk`, `Informe final.docx`).
    public static let documentExtensions: Set<String> = [
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "tex", "dvi", "ps", "eps", "pdf", "qxd", "qxp", "qrk", "indd",
        "pmd", "p65", "ppt", "pptx", "key", "pages", "xls", "xlsx", "wpd", "md", "htm", "html", "fm", "cdr", "ai", "psd",
    ]

    /// The document-info `Title` when it is a real title; nil for junk: no letter or digit, `junkPDFTitles`,
    /// `junkPDFTitlePrefixes`, a name ending in `.<documentExtensions>`, or a single word ending in `.<ext>` (2–5
    /// letters or digits, at least one letter: `rfeet.qrk`, `main.tex`). The previewer then uses the first text line.
    public static func usablePDFTitle(_ title: String?) -> String? {
        guard let title, title.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let lower = title.lowercased()
        if junkPDFTitles.contains(lower) || junkPDFTitlePrefixes.contains(where: { lower.hasPrefix($0) }) { return nil }
        if let dot = lower.lastIndex(of: ".") {
            let ext = lower[lower.index(after: dot)...]
            if documentExtensions.contains(String(ext)) { return nil }
            if !lower.contains(" "), (2...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
               ext.contains(where: { $0.isLetter }) { return nil }
        }
        return title
    }

    /// The document-info `Title` when it is a real title for the PDF at `url` (`usablePDFTitle(_:)`), and not just the
    /// file name of `url` without its extension (`sample` for `…/sample.pdf`, compared case-insensitively after
    /// collapsing whitespace): such a title says nothing the URL does not, so the first text line wins.
    public static func usablePDFTitle(_ title: String?, url: String?) -> String? {
        guard let title = usablePDFTitle(title) else { return nil }
        if let url, let name = LinkPreviewer.fileName(url) {
            var stem = Substring(name)
            if let dot = stem.lastIndex(of: "."), dot != stem.startIndex { stem = stem[..<dot] }
            let a = HTMLText.collapse(String(stem)).lowercased(), b = HTMLText.collapse(title).lowercased()
            if !a.isEmpty, a == b { return nil }
        }
        return title
    }

    /// What a PDF contributes to a preview.
    public struct PDFInfo: Hashable, Sendable {
        /// `Title` of the document information dictionary (collapsed; nil when empty).
        public var title: String?
        /// First line of text of page 1 with a letter or digit (collapsed, ≤ 300 scalars).
        public var firstLine: String?
        /// Page 1 rendered on white, longest side `maxPixelSize`, JPEG.
        public var image: Data?
        public var width: Int
        public var height: Int
        /// True when page 1 may be rendered: everything drawing it decodes fits `PDFBudget` and it draws at most
        /// `PDFBudget.maxRenderOperators` operators. (`image` is nil when it was not asked for, or the render failed.)
        public var renderable: Bool = false
    }

    /// Reads a PDF; nil when it is not one (or cannot be opened). Decoding is bounded by `PDFBudget`: a small file
    /// whose streams inflate to gigabytes (a decompression bomb) costs at most a few dozen MB and a fraction of a second,
    /// and a page that draws more than `PDFBudget.maxRenderOperators` operators is not rendered (rendering time grows
    /// with what is drawn, not with the bytes: 24 KB of Flate can hold half a million full-page strokes).
    /// `render: false` reads only the title and first line (`renderable` still says whether a render may follow:
    /// `renderFirstPage`).
    public static func pdf(_ data: Data, render: Bool = true) -> PDFInfo? {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        guard let (doc, page) = firstPage(data) else { return nil }
        var info = PDFInfo(title: nil, firstLine: nil, image: nil, width: 0, height: 0)
        if let dict = doc.info {
            var str: CGPDFStringRef?
            if CGPDFDictionaryGetString(dict, "Title", &str), let str, let text = CGPDFStringCopyTextString(str) {
                info.title = HTMLText.clean(text as String, max: HTMLMetadata.maxTitle)
            }
        }
        // Streams that could inflate past the budget are never handed to CoreGraphics, which would decode all of them:
        // no text when page 1's content streams do not fit, no render when what drawing it decodes does not.
        let fits = PDFBudget.pageFits(page)
        guard fits.text else { return info }
        let scan = PDFTextCollector.scan(page, countOperators: fits.render)
        info.firstLine = scan.firstLine
        info.renderable = fits.render && scan.operators <= PDFBudget.maxRenderOperators && !scan.cmapCut
        if render, info.renderable, let rendered = Self.render(page) {
            info.image = rendered.data; info.width = rendered.width; info.height = rendered.height
        }
        return info
        #else
        return nil
        #endif
    }

    /// Page 1 of a PDF rendered (see `pdf`), without any budget check: call it only for a PDF whose `PDFInfo.renderable`
    /// is true.
    public static func renderFirstPage(_ data: Data) -> (data: Data, width: Int, height: Int)? {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        guard let (doc, page) = firstPage(data) else { return nil }
        return withExtendedLifetime(doc) { render(page) }
        #else
        return nil
        #endif
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    /// Page 1 of an unlocked PDF (the empty user password is tried), nil when `data` is not a PDF that opens.
    static func firstPage(_ data: Data) -> (CGPDFDocument, CGPDFPage)? {
        guard data.starts(with: Array("%PDF-".utf8)) || data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
              let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else { return nil }
        if doc.isEncrypted && !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        guard doc.isUnlocked, doc.numberOfPages >= 1, let page = doc.page(at: 1) else { return nil }
        return (doc, page)
    }

    /// Page rendered on white: crop box, page rotation applied, longest side `maxPixelSize`.
    static func render(_ page: CGPDFPage) -> (data: Data, width: Int, height: Int)? {
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let sideways = rotation == 90 || rotation == 270
        let pw = sideways ? box.height : box.width
        let ph = sideways ? box.width : box.height
        let scale = CGFloat(maxPixelSize) / max(pw, ph)
        let w = max(1, Int((pw * scale).rounded())), h = max(1, Int((ph * scale).rounded()))
        guard let image = draw(width: w, height: h, opaque: true, { ctx in
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: CGFloat(w) / pw, y: CGFloat(h) / ph)
            switch rotation {
            case 90: ctx.translateBy(x: 0, y: ph); ctx.rotate(by: -.pi / 2)
            case 180: ctx.translateBy(x: pw, y: ph); ctx.rotate(by: .pi)
            case 270: ctx.translateBy(x: pw, y: 0); ctx.rotate(by: .pi / 2)
            default: break
            }
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.clip(to: box)
            ctx.interpolationQuality = .high
            ctx.drawPDFPage(page)
        }), let data = encode(image, jpeg: true) else { return nil }
        return (data, w, h)
    }

    static func draw(width: Int, height: Int, opaque: Bool, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        body(ctx)
        return ctx.makeImage()
    }

    static func encode(_ image: CGImage, jpeg: Bool) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = jpeg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
    #endif
}

/// Decoding budget of a PDF read for a preview (`PreviewImaging.pdf`), identical in the Kotlin port (`PdfBudget`).
///
/// A PDF stream's decoded size is only known after decoding it, and CoreGraphics decodes a whole stream at once
/// (`CGPDFStreamCopyData`, the content-stream scanner, drawing). So streams are judged by their **worst case**: the
/// declared `/Length` times the largest expansion of each filter in `/Filter` (`expansion(filters:)`). A stream whose
/// worst case does not fit, whose `/Length` is missing or whose filters are not known here, is not decoded.
///
/// - A font's `ToUnicode` CMap is used only when its worst case is ≤ `maxToUnicodeBytes`; only the first
///   `maxCMapTextBytes` of it are parsed, and once `maxCMapTotalBytes` of CMap text have been parsed for a document, later
///   fonts are read as if they had no `ToUnicode` (a simple font as windows-1252, a composite font not at all).
/// - A CMap creates at most `maxCMapEntries` code → text entries, and a document `maxCMapTotalEntries`.
/// - Page 1's first text line is read only when the worst case of its content streams together is ≤ `maxContentBytes`;
///   it is rendered only when, in addition, everything drawing it decodes fits (`ResourceWalk`) and it draws at most
///   `maxRenderOperators` operators (Form XObjects counted each time they are drawn). Otherwise the PDF gives only its
///   document-info title (and first line).
/// - The Kotlin core, which decodes streams itself, also stops every filter at a cap (`PdfFilters`) and reads text from
///   at most the first 16 MiB of the decoded content (CoreGraphics reads all of it: a first line that only appears past
///   16 MiB of content is the one known difference).
public enum PDFBudget {
    /// Worst-case decoded size of a `ToUnicode` stream that is decoded (32 MiB).
    public static let maxToUnicodeBytes = 32 << 20
    /// Bytes of one CMap that are parsed (its first 2 MiB).
    public static let maxCMapTextBytes = 2 << 20
    /// CMap bytes parsed per document (8 MiB).
    public static let maxCMapTotalBytes = 8 << 20
    /// Worst-case decoded size of page 1's content streams together (256 MiB; for a render, with those of its Form
    /// XObjects, tiling patterns and Type 3 glyphs).
    public static let maxContentBytes = 256 << 20
    /// Worst-case decoded size of the fonts a render decodes: CMaps and embedded font programs (512 MiB).
    public static let maxFontBytes = 512 << 20
    /// Declared pixels of the images a render decodes, soft masks included (64 M).
    public static let maxImagePixels = 64 << 20
    /// Nesting of resource dictionaries (Form XObject inside Form XObject…) a render may have.
    public static let maxResourceDepth = 8
    /// Fonts, XObjects, patterns and glyph procedures looked at, at most, before a render is given up.
    public static let maxResourceVisits = 4096
    /// Code → text entries one `ToUnicode` CMap may create: a `bfrange` line of 27 bytes maps up to 65 536 codes, so 2 MiB of
    /// CMap text could otherwise create billions of entries. Parsing stops at the first `bfchar` / `bfrange` entry that would
    /// go past it (the entries before it are kept), and page 1 is then not rendered (a hostile CMap: some renderers expand
    /// it whole).
    public static let maxCMapEntries = 65_536
    /// CMap entries created per document (4 × `maxCMapEntries`); once they are used up, later fonts read as if they had
    /// no `ToUnicode` (as past `maxCMapTotalBytes`).
    public static let maxCMapTotalEntries = 262_144
    /// Operators of `renderOperators` page 1 may draw to be rendered, counting a Form XObject's operators (and its own
    /// forms') each time it is drawn. Rendering time grows with what is drawn, not with the bytes: 24 KB of Flate hold
    /// half a million full-page strokes (minutes of CPU); 50 000 operators take at most a few seconds.
    public static let maxRenderOperators = 50_000
    /// Operators counted against `maxRenderOperators`: path construction (`m l c v y h re`), painting (`S s f F f* B B* b
    /// b* n`), clipping (`W W*`), text showing (`Tj TJ ' "`), shadings (`sh`) and XObjects (`Do`).
    public static let renderOperators = ["m", "l", "c", "v", "y", "h", "re", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*",
                                         "n", "W", "W*", "Tj", "TJ", "'", "\"", "sh", "Do"]

    /// Largest output/input ratio of a filter: `FlateDecode` 1032 (deflate's maximum), `LZWDecode` 4096, `RunLengthDecode`
    /// 64, `ASCII85Decode` 4 (`z`), `ASCIIHexDecode` and `Crypt` 1 (abbreviations too). Nil for any other filter (image
    /// codecs: not expected in text streams).
    public static func expansion(filter: String) -> Int? {
        switch filter {
        case "FlateDecode", "Fl": return 1032
        case "LZWDecode", "LZW": return 4096
        case "RunLengthDecode", "RL": return 64
        case "ASCII85Decode", "A85": return 4
        case "ASCIIHexDecode", "AHx", "Crypt": return 1
        default: return nil
        }
    }

    /// Worst-case decoded size of a stream: `length` times the expansion of every filter (saturating); nil when the
    /// length is missing or negative or a filter is unknown.
    public static func worstCase(length: Int?, filters: [String]) -> Int? {
        guard let length, length >= 0 else { return nil }
        var size = length
        for f in filters {
            guard let ratio = expansion(filter: f) else { return nil }
            let (m, overflow) = size.multipliedReportingOverflow(by: ratio)
            size = overflow ? Int.max : m
        }
        return size
    }

    #if canImport(ImageIO) && canImport(CoreGraphics)
    /// `worstCase` of a CoreGraphics stream (`/Length` an integer, `/Filter` a name or an array of names).
    static func worstCase(_ stream: CGPDFStreamRef) -> Int? {
        guard let dict = CGPDFStreamGetDictionary(stream) else { return nil }
        var length: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dict, "Length", &length) else { return nil }
        var filters: [String] = []
        var name: UnsafePointer<CChar>?
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetName(dict, "Filter", &name), let name {
            filters = [String(cString: name)]
        } else if CGPDFDictionaryGetArray(dict, "Filter", &array), let array {
            for i in 0..<CGPDFArrayGetCount(array) {
                var n: UnsafePointer<CChar>?
                guard CGPDFArrayGetName(array, i, &n), let n else { return nil }
                filters.append(String(cString: n))
            }
        } else {
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dict, "Filter", &object), let object, CGPDFObjectGetType(object) != .null { return nil }
        }
        return worstCase(length: Int(length), filters: filters)
    }

    /// Whether page 1 may be read for text (`text`: its content streams fit `maxContentBytes`) and rendered (`render`:
    /// `ResourceWalk` of everything CoreGraphics decodes to draw it fits).
    static func pageFits(_ page: CGPDFPage) -> (text: Bool, render: Bool) {
        guard let dict = page.dictionary else { return (true, true) }
        var walk = ResourceWalk()
        walk.contents(of: dict)
        let text = walk.ok && walk.content <= maxContentBytes
        guard text else { return (false, false) }
        if let resources = inheritedResources(dict) { walk.resources(resources, depth: 0) }
        return (true, walk.fits)
    }

    /// `/Resources` of a page, else of its nearest ancestor (`/Parent` chain, at most 64 levels).
    static func inheritedResources(_ page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page
        var depth = 0
        while let n = node, depth < 64 {
            var r: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(n, "Resources", &r), let r { return r }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(n, "Parent", &parent) ? parent : nil
            depth += 1
        }
        return nil
    }

    /// What drawing a page decodes, judged by worst cases (each stream counted once): content streams (the page's, Form
    /// XObjects', tiling patterns', Type 3 glyph procedures) ≤ `maxContentBytes`; fonts' `ToUnicode` / CMap `Encoding`
    /// streams (each ≤ `maxToUnicodeBytes`) and embedded font programs (`FontFile`, `FontFile2`, `FontFile3`, also of
    /// a Type 0 font's descendant) ≤ `maxFontBytes` together; images (and their soft masks) ≤ `maxImagePixels` declared
    /// pixels together (CoreGraphics decodes no more of an image than its size needs). Resource dictionaries nest at most
    /// `maxResourceDepth` levels and at most `maxResourceVisits` fonts / XObjects / patterns / glyph procedures are looked
    /// at. Shadings and graphics-state soft masks are not checked.
    struct ResourceWalk {
        var content = 0, fonts = 0, pixels = 0, visits = 0
        var ok = true
        var seen = Set<OpaquePointer>()

        var fits: Bool { ok && content <= maxContentBytes && fonts <= maxFontBytes && pixels <= maxImagePixels }

        static func add(_ total: inout Int, _ v: Int) {
            let (sum, overflow) = total.addingReportingOverflow(v)
            total = overflow ? Int.max : sum
        }

        /// True the first time `stream` is met.
        mutating func first(_ stream: CGPDFStreamRef) -> Bool { seen.insert(stream.rawValue).inserted }

        mutating func visit() -> Bool {
            visits += 1
            if visits > maxResourceVisits { ok = false }
            return ok
        }

        /// Adds a stream's worst case to `total` (once); an unknown worst case fails the walk.
        mutating func count(_ stream: CGPDFStreamRef, into total: WritableKeyPath<ResourceWalk, Int>) {
            guard first(stream) else { return }
            guard let w = worstCase(stream) else { ok = false; return }
            Self.add(&self[keyPath: total], w)
        }

        mutating func contents(of page: CGPDFDictionaryRef) {
            var stream: CGPDFStreamRef?
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetStream(page, "Contents", &stream), let stream {
                count(stream, into: \.content)
            } else if CGPDFDictionaryGetArray(page, "Contents", &array), let array {
                for i in 0..<CGPDFArrayGetCount(array) {
                    var s: CGPDFStreamRef?
                    if CGPDFArrayGetStream(array, i, &s), let s { count(s, into: \.content) }
                }
            }
        }

        static func entries(_ dict: CGPDFDictionaryRef, _ key: String) -> [String] {
            var sub: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, key, &sub), let sub else { return [] }
            var keys: [String] = []
            CGPDFDictionaryApplyBlock(sub, { k, _, _ in keys.append(String(cString: k)); return true }, nil)
            return keys
        }

        mutating func resources(_ r: CGPDFDictionaryRef, depth: Int) {
            guard ok else { return }
            guard depth <= maxResourceDepth else { ok = false; return }
            var sub: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(r, "Font", &sub), let fontDict = sub {
                for key in Self.entries(r, "Font") {
                    guard visit() else { return }
                    var f: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(fontDict, key, &f), let f { font(f, depth: depth) }
                }
            }
            if CGPDFDictionaryGetDictionary(r, "XObject", &sub), let xobjects = sub {
                for key in Self.entries(r, "XObject") {
                    guard visit() else { return }
                    var x: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(xobjects, key, &x), let x { xobject(x, depth: depth) }
                }
            }
            if CGPDFDictionaryGetDictionary(r, "Pattern", &sub), let patterns = sub {
                for key in Self.entries(r, "Pattern") {
                    guard visit() else { return }
                    var x: CGPDFStreamRef?
                    if CGPDFDictionaryGetStream(patterns, key, &x), let x { form(x, depth: depth) }
                }
            }
        }

        /// A content stream with its own resources (Form XObject, tiling pattern).
        mutating func form(_ x: CGPDFStreamRef, depth: Int) {
            guard first(x) else { return }
            guard let w = worstCase(x) else { ok = false; return }
            Self.add(&content, w)
            var r: CGPDFDictionaryRef?
            if let d = CGPDFStreamGetDictionary(x), CGPDFDictionaryGetDictionary(d, "Resources", &r), let r {
                resources(r, depth: depth + 1)
            }
        }

        mutating func xobject(_ x: CGPDFStreamRef, depth: Int) {
            guard let d = CGPDFStreamGetDictionary(x) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(d, "Subtype", &subtype), let subtype else { return }
            switch String(cString: subtype) {
            case "Form": form(x, depth: depth)
            case "Image":
                image(x)
                var mask: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(d, "SMask", &mask), let mask { image(mask) }
            default: break
            }
        }

        mutating func image(_ x: CGPDFStreamRef) {
            guard first(x), let d = CGPDFStreamGetDictionary(x) else { return }
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h), w > 0, h > 0 else { return }
            let (px, overflow) = Int(w).multipliedReportingOverflow(by: Int(h))
            Self.add(&pixels, overflow ? Int.max : px)
        }

        mutating func font(_ f: CGPDFDictionaryRef, depth: Int) {
            var s: CGPDFStreamRef?
            for key in ["ToUnicode", "Encoding"] where CGPDFDictionaryGetStream(f, key, &s) {
                guard let s else { continue }
                if let w = worstCase(s), w <= maxToUnicodeBytes { count(s, into: \.fonts) } else { ok = false; return }
            }
            var descriptor: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetDictionary(f, "FontDescriptor", &descriptor) {
                var descendants: CGPDFArrayRef?
                var cid: CGPDFDictionaryRef?
                if CGPDFDictionaryGetArray(f, "DescendantFonts", &descendants), let descendants,
                   CGPDFArrayGetDictionary(descendants, 0, &cid), let cid {
                    CGPDFDictionaryGetDictionary(cid, "FontDescriptor", &descriptor)
                }
            }
            if let descriptor {
                for key in ["FontFile", "FontFile2", "FontFile3"] where CGPDFDictionaryGetStream(descriptor, key, &s) {
                    if let s { count(s, into: \.fonts) }
                }
            }
            var procs: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(f, "CharProcs", &procs), let procs {
                for key in Self.entries(f, "CharProcs") {
                    guard visit() else { return }
                    if CGPDFDictionaryGetStream(procs, key, &s), let s { count(s, into: \.content) }
                }
                var r: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(f, "Resources", &r), let r { resources(r, depth: depth + 1) }
            }
        }
    }
    #endif
}

#if canImport(ImageIO) && canImport(CoreGraphics)
/// Collects the text of a PDF page line by line with `CGPDFScanner` (text-showing operators `Tj`, `TJ`, `'`,
/// `"`; a new line on `T*`, `'`, `"`, `Td`/`TD` with a vertical move and `Tm` with another baseline). Strings are
/// decoded with the font's `ToUnicode` CMap when it has one (within `PDFBudget`); simple fonts without it as
/// windows-1252; composite fonts without it are skipped. Once the first line is found every text callback returns at
/// once, so no further font is decoded.
///
/// The same scan counts what drawing the page costs (`PDFBudget.renderOperators`, Form XObjects included each time they
/// are drawn: `PDFOperatorCount`); it stops as soon as the first line is known and the count is past
/// `PDFBudget.maxRenderOperators` (or right after the first line when no count is wanted).
final class PDFTextCollector {
    var lines: [String] = []
    /// CMap bytes parsed so far (`PDFBudget.maxCMapTotalBytes`).
    var cmapBytes = 0
    /// CMap entries created so far (`PDFBudget.maxCMapTotalEntries`).
    var cmapEntries = 0
    /// A CMap read for the text stopped at `PDFBudget.maxCMapEntries`: a hostile one, which some renderers expand whole.
    var cmapCut = false
    var current = ""
    var decoder: FontDecoder?
    var decoders: [String: FontDecoder] = [:]
    var lastMatrixY: CGFloat?
    let fonts: CGPDFDictionaryRef?
    /// Render cost of the page; nil when it is not counted.
    let count: PDFOperatorCount?

    init(page: CGPDFPage, countOperators: Bool) {
        var fonts: CGPDFDictionaryRef?
        if let dict = page.dictionary {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources {
                CGPDFDictionaryGetDictionary(resources, "Font", &fonts)
            }
        }
        self.fonts = fonts
        self.count = countOperators ? PDFOperatorCount(forms: PDFFormCosts(), depth: 0) : nil
    }

    var done: Bool { !lines.isEmpty }

    static func firstLine(of page: CGPDFPage) -> String? { scan(page, countOperators: false).firstLine }

    /// First text line of page 1 and, with `countOperators`, the operators drawing it takes (saturating; any value past
    /// `PDFBudget.maxRenderOperators` means "too many"); 0 when not counted.
    static func scan(_ page: CGPDFPage, countOperators: Bool) -> (firstLine: String?, operators: Int, cmapCut: Bool) {
        let collector = PDFTextCollector(page: page, countOperators: countOperators)
        guard let table = CGPDFOperatorTableCreate() else { return (nil, 0, false) }
        defer { CGPDFOperatorTableRelease(table) }
        func me(_ info: UnsafeMutableRawPointer?) -> PDFTextCollector? {
            info.map { Unmanaged<PDFTextCollector>.fromOpaque($0).takeUnretainedValue() }
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            guard let c = me(info), !c.done else { return }
            var size: CGPDFReal = 0
            _ = CGPDFScannerPopNumber(scanner, &size)
            var name: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &name), let name { c.setFont(String(cString: name)) }
        }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            guard let c = me(info) else { return }
            c.counted(scanner)
            guard !c.done else { return }
            c.show(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "'") { scanner, info in
            guard let c = me(info) else { return }
            c.counted(scanner)
            guard !c.done else { return }
            c.newline(); c.show(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "\"") { scanner, info in
            guard let c = me(info) else { return }
            c.counted(scanner)
            guard !c.done else { return }
            c.newline(); c.show(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            guard let c = me(info) else { return }
            c.counted(scanner)
            guard !c.done else { return }
            var array: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner, &array), let array else { return }
            for i in 0..<CGPDFArrayGetCount(array) {
                var str: CGPDFStringRef?
                var num: CGPDFReal = 0
                if CGPDFArrayGetString(array, i, &str), let str {
                    c.current += c.decode(str)
                } else if CGPDFArrayGetNumber(array, i, &num), num < -200 {
                    c.current += " "
                }
            }
            c.stopIfFinished(scanner)
        }
        for op in ["Td", "TD"] {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let c = me(info), !c.done else { return }
                var ty: CGPDFReal = 0
                if CGPDFScannerPopNumber(scanner, &ty), abs(ty) > 0.01 { c.newline() }
                c.stopIfFinished(scanner)
            }
        }
        CGPDFOperatorTableSetCallback(table, "T*") { scanner, info in
            guard let c = me(info), !c.done else { return }
            c.newline()
            c.stopIfFinished(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
            guard let c = me(info), !c.done else { return }
            var f: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &f) else { return }
            if let last = c.lastMatrixY, abs(last - f) > 0.01 { c.newline() }
            c.lastMatrixY = f
            c.stopIfFinished(scanner)
        }
        if countOperators {
            for op in PDFBudget.renderOperators where !["Tj", "TJ", "'", "\""].contains(op) {
                CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                    guard let c = me(info) else { return }
                    c.counted(scanner)
                }
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                guard let c = me(info), let count = c.count else { return }
                count.drawXObject(scanner)
                c.stopIfFinished(scanner)
            }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(collector).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        collector.newline()
        return (collector.lines.first, collector.count?.total ?? 0, collector.cmapCut)
    }

    /// One counted operator.
    func counted(_ scanner: CGPDFScannerRef) {
        guard let count else { return }
        count.add(1)
        stopIfFinished(scanner)
    }

    /// Stops the scan once nothing more can change its result: the first line is known and the render cost is either not
    /// counted or already past the budget.
    func stopIfFinished(_ scanner: CGPDFScannerRef) {
        guard done, count?.isOver ?? true else { return }
        CGPDFScannerStop(scanner)
    }

    func newline() {
        defer { current = "" }
        guard !done, current.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }),
              let line = HTMLText.clean(current, max: HTMLMetadata.maxTitle) else { return }
        lines.append(line)
    }

    func show(_ scanner: CGPDFScannerRef) {
        var str: CGPDFStringRef?
        guard !done, CGPDFScannerPopString(scanner, &str), let str else { return }
        current += decode(str)
    }

    func setFont(_ name: String) {
        if let d = decoders[name] { decoder = d; return }
        var font: CGPDFDictionaryRef?
        guard let fonts, CGPDFDictionaryGetDictionary(fonts, name, &font), let font else { decoder = nil; return }
        let d = FontDecoder(font: font, cmapBytes: &cmapBytes, cmapEntries: &cmapEntries)
        if d.cut { cmapCut = true }
        decoders[name] = d
        decoder = d
    }

    func decode(_ str: CGPDFStringRef) -> String {
        guard let ptr = CGPDFStringGetBytePtr(str) else { return "" }
        let bytes = Array(UnsafeBufferPointer(start: ptr, count: CGPDFStringGetLength(str)))
        return (decoder ?? FontDecoder.simple).decode(bytes)
    }

    /// Maps the codes of one font to text.
    struct FontDecoder {
        var map: [UInt32: String] = [:]
        var codeBytes = 1
        /// No ToUnicode on a composite font: its codes are glyph ids.
        var undecodable = false
        var hasMap = false
        /// The last `parseCMap` stopped at its entry budget.
        var cut = false

        static let simple = FontDecoder()

        init() {}

        /// `cmapBytes` / `cmapEntries`: CMap bytes parsed and entries created so far in the document (updated).
        init(font: CGPDFDictionaryRef, cmapBytes: inout Int, cmapEntries: inout Int) {
            var subtype: UnsafePointer<CChar>?
            let isComposite = CGPDFDictionaryGetName(font, "Subtype", &subtype) && subtype.map { String(cString: $0) } == "Type0"
            var stream: CGPDFStreamRef?
            if CGPDFDictionaryGetStream(font, "ToUnicode", &stream), let stream, cmapBytes < PDFBudget.maxCMapTotalBytes,
               cmapEntries < PDFBudget.maxCMapTotalEntries,
               let worst = PDFBudget.worstCase(stream), worst <= PDFBudget.maxToUnicodeBytes {
                var format = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(stream, &format) as Data? {
                    let text = data.prefix(PDFBudget.maxCMapTextBytes)
                    cmapBytes += text.count
                    let limit = min(PDFBudget.maxCMapEntries, PDFBudget.maxCMapTotalEntries - cmapEntries)
                    cmapEntries += parseCMap(String(decoding: text, as: UTF8.self), composite: isComposite, maxEntries: limit)
                }
            } else if isComposite {
                // No ToUnicode, or one past the budget (read as if it were absent).
                undecodable = true
            }
        }

        /// Parses a `ToUnicode` CMap; returns the entries it created (at most `maxEntries`: parsing stops at the first
        /// entry past it). Codes are 1 byte for a simple font whatever its `codespacerange` says (only a composite
        /// font's codes have the width of the range: Adobe tools write `<0000> <FFFF>` for one-byte Type 1 fonts);
        /// 2 bytes by default for a composite font.
        @discardableResult
        mutating func parseCMap(_ text: String, composite: Bool, maxEntries: Int = PDFBudget.maxCMapEntries) -> Int {
            codeBytes = composite ? 2 : 1
            hasMap = true
            var entries = 0
            var stopped = false
            defer { cut = stopped }
            /// Room for `n` more entries (false: stop parsing).
            func take(_ n: Int) -> Bool {
                guard n <= maxEntries - entries else { stopped = true; return false }
                entries += n
                return true
            }
            // Tokens: <hex>, [, ], and words.
            var tokens: [String] = []
            var i = text.startIndex
            while i < text.endIndex {
                let ch = text[i]
                if ch == "<" {
                    let end = text[i...].firstIndex(of: ">") ?? text.endIndex
                    tokens.append(String(text[i..<min(text.endIndex, text.index(after: end))]))
                    i = end < text.endIndex ? text.index(after: end) : end
                } else if ch == "[" || ch == "]" {
                    tokens.append(String(ch)); i = text.index(after: i)
                } else if ch.isWhitespace {
                    i = text.index(after: i)
                } else {
                    var j = i
                    while j < text.endIndex && !text[j].isWhitespace && text[j] != "<" && text[j] != "[" && text[j] != "]" { j = text.index(after: j) }
                    tokens.append(String(text[i..<j])); i = j
                }
            }
            func hex(_ t: String) -> [UInt8]? {
                guard t.hasPrefix("<"), t.hasSuffix(">") else { return nil }
                let digits = Array(t.dropFirst().dropLast().filter { !$0.isWhitespace })
                guard digits.count % 2 == 0 else { return nil }
                var out: [UInt8] = []
                var k = 0
                while k < digits.count {
                    guard let b = UInt8(String(digits[k...k + 1]), radix: 16) else { return nil }
                    out.append(b); k += 2
                }
                return out
            }
            func code(_ b: [UInt8]) -> UInt32 { b.reduce(0) { $0 << 8 | UInt32($1) } }
            func utf16(_ b: [UInt8]) -> [UInt16] {
                stride(from: 0, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }
            }
            var k = 0
            var section = ""
            parsing: while k < tokens.count {
                let t = tokens[k]
                switch t {
                case "begincodespacerange", "beginbfchar", "beginbfrange": section = t; k += 1; continue
                case "endcodespacerange", "endbfchar", "endbfrange": section = ""; k += 1; continue
                default: break
                }
                switch section {
                case "begincodespacerange":
                    if composite, let lo = hex(t), !lo.isEmpty { codeBytes = lo.count }
                    k += 2
                case "beginbfchar":
                    if k + 1 < tokens.count, let src = hex(tokens[k]), let dst = hex(tokens[k + 1]) {
                        guard take(1) else { break parsing }
                        map[code(src)] = String(decoding: utf16(dst), as: UTF16.self)
                    }
                    k += 2
                case "beginbfrange":
                    guard k + 2 < tokens.count, let lo = hex(tokens[k]), let hi = hex(tokens[k + 1]) else { k += 1; continue }
                    let a = code(lo), b = code(hi)
                    if tokens[k + 2] == "[" {
                        var m = k + 3
                        var c = a
                        var past = false
                        while m < tokens.count && tokens[m] != "]" {
                            if let dst = hex(tokens[m]), c <= b, !past {
                                guard take(1) else { break parsing }
                                map[c] = String(decoding: utf16(dst), as: UTF16.self)
                            }
                            // Codes are 32-bit at most: a range ending at <FFFFFFFF> stops there (no wrap to 0).
                            if c == UInt32.max { past = true } else { c += 1 }
                            m += 1
                        }
                        k = m + 1
                    } else {
                        if let dst = hex(tokens[k + 2]), b >= a, b - a < 65_536 {
                            var units = utf16(dst)
                            if !units.isEmpty {
                                guard take(Int(b - a) + 1) else { break parsing }
                                for c in a...b {
                                    map[c] = String(decoding: units, as: UTF16.self)
                                    units[units.count - 1] &+= 1
                                }
                            }
                        }
                        k += 3
                    }
                default:
                    k += 1
                }
            }
            return entries
        }

        func decode(_ bytes: [UInt8]) -> String {
            if undecodable { return "" }
            if !hasMap {
                return String(data: Data(bytes), encoding: .windowsCP1252) ?? String(decoding: bytes.map { UInt16($0) }, as: UTF16.self)
            }
            var out = ""
            var i = 0
            while i + codeBytes <= bytes.count {
                let c = bytes[i..<i + codeBytes].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                if let s = map[c] { out += s }
                i += codeBytes
            }
            return out
        }
    }
}

/// Form XObject costs shared by the scans of one page (`PDFOperatorCount`): each form's own cost is counted once, and the
/// forms being scanned (a form drawing itself, directly or not, never ends).
final class PDFFormCosts {
    var known: [OpaquePointer: Int] = [:]
    var active: Set<OpaquePointer> = []
}

/// Running count of `PDFBudget.renderOperators` in one content stream (page 1, or a Form XObject it draws). A `Do` of a
/// Form XObject adds 1 plus the form's own count (its operators and the forms it draws, `formCost`); a form nested deeper
/// than `PDFBudget.maxResourceDepth`, one that draws itself, or one that cannot be read counts as past the budget.
final class PDFOperatorCount {
    var total = 0
    let forms: PDFFormCosts
    let depth: Int

    init(forms: PDFFormCosts, depth: Int) { self.forms = forms; self.depth = depth }

    static let over = PDFBudget.maxRenderOperators + 1
    var isOver: Bool { total > PDFBudget.maxRenderOperators }

    func add(_ n: Int) {
        let (sum, overflow) = total.addingReportingOverflow(n)
        total = overflow ? Int.max : sum
    }

    /// `Do`: 1, plus the cost of a Form XObject (images and unknown names cost only the operator).
    func drawXObject(_ scanner: CGPDFScannerRef) {
        add(1)
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return }
        let content = CGPDFScannerGetContentStream(scanner)
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name) else { return }
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Form" else { return }
        add(formCost(stream, parent: content))
    }

    /// Operators drawing a Form XObject takes (its content and the forms it draws), past the budget at most `over`.
    func formCost(_ stream: CGPDFStreamRef, parent: CGPDFContentStreamRef) -> Int {
        let key = stream.rawValue
        if let known = forms.known[key] { return known }
        guard depth < PDFBudget.maxResourceDepth, !forms.active.contains(key), let dict = CGPDFStreamGetDictionary(stream),
              let table = CGPDFOperatorTableCreate() else { return Self.over }
        forms.active.insert(key)
        defer { forms.active.remove(key); CGPDFOperatorTableRelease(table) }
        // A form without resources of its own uses its parent's (looked up through `parent`).
        var resources: CGPDFDictionaryRef?
        if !CGPDFDictionaryGetDictionary(dict, "Resources", &resources) { resources = dict }
        func me(_ info: UnsafeMutableRawPointer?) -> PDFOperatorCount? {
            info.map { Unmanaged<PDFOperatorCount>.fromOpaque($0).takeUnretainedValue() }
        }
        for op in PDFBudget.renderOperators where op != "Do" {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let c = me(info) else { return }
                c.add(1)
                if c.isOver { CGPDFScannerStop(scanner) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let c = me(info) else { return }
            c.drawXObject(scanner)
            if c.isOver { CGPDFScannerStop(scanner) }
        }
        let inner = PDFOperatorCount(forms: forms, depth: depth + 1)
        let content = CGPDFContentStreamCreateWithStream(stream, resources!, parent)
        defer { CGPDFContentStreamRelease(content) }
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(inner).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        let cost = min(inner.total, Self.over)
        forms.known[key] = cost
        return cost
    }
}
#endif
