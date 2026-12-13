import Foundation
import CoreGraphics

// A7 and A8 of «Core additions for Lecturas» (docs/SPEC.md): document metadata and page facts. Libreta's own import
// does not call them.

/// Document metadata (A7): the Info dictionary's strings, the catalog's `/Lang` and its `/Metadata` stream (XMP).
/// Strings are returned as CoreGraphics decodes them (PDFDocEncoding or UTF-16), cut to `maxStringScalars`; callers
/// clean and judge them.
public struct PDFMetadata: Hashable, Sendable {
    public var title: String?
    public var author: String?
    public var subject: String?
    public var keywords: String?
    public var creator: String?
    public var producer: String?
    /// Non-standard `/Publisher` and `/ISBN` keys some tools write.
    public var publisher: String?
    public var isbn: String?
    /// Catalog `/Lang` (a BCP 47 tag as the file has it).
    public var language: String?
    /// The catalog's `/Metadata` stream decoded (XMP packet bytes), nil when absent, undecodable or larger than
    /// `maxXMPBytes`.
    public var xmp: Data?

    public init(title: String? = nil, author: String? = nil, subject: String? = nil, keywords: String? = nil,
                creator: String? = nil, producer: String? = nil, publisher: String? = nil, isbn: String? = nil,
                language: String? = nil, xmp: Data? = nil) {
        self.title = title; self.author = author; self.subject = subject; self.keywords = keywords
        self.creator = creator; self.producer = producer; self.publisher = publisher; self.isbn = isbn
        self.language = language; self.xmp = xmp
    }

    /// Largest decoded XMP packet kept (4 MiB).
    public static let maxXMPBytes = 4 << 20
    /// Longest Info string kept, in Unicode scalars (longer ones are cut).
    public static let maxStringScalars = 4096

    /// Reads the metadata of an open document. Never throws: missing or malformed entries are nil. The XMP stream
    /// is decoded only when its worst-case size fits `PDFBudget.maxContentBytes` (decompression bombs are skipped).
    public static func read(document doc: CGPDFDocument) -> PDFMetadata {
        var m = PDFMetadata()
        if let info = doc.info {
            m.title = string(info, "Title")
            m.author = string(info, "Author")
            m.subject = string(info, "Subject")
            m.keywords = string(info, "Keywords")
            m.creator = string(info, "Creator")
            m.producer = string(info, "Producer")
            m.publisher = string(info, "Publisher")
            m.isbn = string(info, "ISBN")
        }
        if let catalog = doc.catalog {
            m.language = string(catalog, "Lang")
            var stream: CGPDFStreamRef?
            if CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream,
               let worst = PDFBudget.worstCase(stream), worst <= PDFBudget.maxContentBytes {
                var format = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw, data.count <= maxXMPBytes {
                    m.xmp = data
                }
            }
        }
        return m
    }

    static func string(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
        var str: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dict, key, &str), let str, let text = CGPDFStringCopyTextString(str) as String? else {
            return nil
        }
        let scalars = text.unicodeScalars
        if scalars.count <= maxStringScalars { return text }
        var cut = String.UnicodeScalarView()
        cut.append(contentsOf: scalars.prefix(maxStringScalars))
        return String(cut)
    }

    /// `{title, author, subject, keywords, creator, producer, publisher, isbn, language, xmpBytes}` (null for absent
    /// entries), for tests and the CLI.
    public var json: JSONValue {
        func s(_ v: String?) -> JSONValue { v.map(JSONValue.string) ?? .null }
        return .object(["title": s(title), "author": s(author), "subject": s(subject), "keywords": s(keywords),
                        "creator": s(creator), "producer": s(producer), "publisher": s(publisher), "isbn": s(isbn),
                        "language": s(language), "xmpBytes": xmp.map { .int($0.count) } ?? .null])
    }
}

/// What a page holds (A8), for deciding whether a first page is a cover.
public struct PDFPageFacts: Hashable, Sendable {
    /// Unicode scalars of general category L* or N* in the page text (`PDFExtractionSession.text`).
    public var letters: Int
    /// Images drawn: image XObjects through `Do` and inline images (`BI … EI`), also inside Form XObjects.
    public var images: Int
    /// Area of the largest image (its unit square placed by the CTM, as an axis-aligned box) intersected with the
    /// crop box, ÷ the crop box's area; 0…1, rounded to 0.0001.
    public var largestImageCoverage: Double

    public init(letters: Int, images: Int, largestImageCoverage: Double) {
        self.letters = letters; self.images = images; self.largestImageCoverage = largestImageCoverage
    }

    public var json: JSONValue {
        .object(["letters": .int(letters), "images": .int(images), "largestImageCoverage": .number(largestImageCoverage)])
    }

    /// Operators read per page (content and forms together) before the scan stops.
    public static let maxOperators = 200_000

    /// Facts of page `pageIndex` (0-based) of an open document; zero facts out of range. Letters come from a fresh
    /// extraction session with `limits`; images from a scan of the page's content (and its Form XObjects, nested up
    /// to `PDFBudget.maxResourceDepth`, cycles skipped) within `PDFBudget.maxContentBytes`, `maxOperators` and the
    /// per-page deadline of `limits`.
    public static func facts(document doc: CGPDFDocument, pageIndex: Int, limits: ExtractionLimits = .libreta) -> PDFPageFacts {
        let session = PDFTextExtractor.session(document: doc, limits: limits)
        return facts(document: doc, pageIndex: pageIndex, text: session.text(pageIndex), limits: limits)
    }

    /// Facts when the page's text is already known (an indexer's session).
    public static func facts(document doc: CGPDFDocument, pageIndex: Int, text: String,
                             limits: ExtractionLimits = .libreta) -> PDFPageFacts {
        let letters = text.unicodeScalars.reduce(0) { n, s in
            switch s.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: return n + 1
            default: return n
            }
        }
        guard pageIndex >= 0, pageIndex < doc.numberOfPages, let page = doc.page(at: pageIndex + 1) else {
            return PDFPageFacts(letters: letters, images: 0, largestImageCoverage: 0)
        }
        let scan = ImageScan(page: page, deadline: Date().addingTimeInterval(limits.perPageSeconds))
        scan.run()
        let crop = page.getBoxRect(.cropBox)
        let cropArea = Double(crop.width * crop.height)
        var best = 0.0
        if cropArea > 0 {
            for r in scan.placements {
                let i = r.intersection(crop)
                guard !i.isNull, !i.isEmpty else { continue }
                best = max(best, Double(i.width * i.height) / cropArea)
            }
        }
        best = (min(1, best) * 10_000).rounded() / 10_000
        return PDFPageFacts(letters: letters, images: scan.placements.count, largestImageCoverage: best)
    }

    /// Scans a page for image placements with the CTM (`q`, `Q`, `cm`, form `/Matrix`).
    final class ImageScan {
        let page: CGPDFPage
        let deadline: Date
        var ctm = CGAffineTransform.identity
        var stack: [CGAffineTransform] = []
        var placements: [CGRect] = []
        var operators = 0
        var stopped = false
        var activeForms = Set<OpaquePointer>()
        var budget = PDFBudget.maxContentBytes
        var table: CGPDFOperatorTableRef?

        init(page: CGPDFPage, deadline: Date) {
            self.page = page
            self.deadline = deadline
        }

        func step(_ scanner: CGPDFScannerRef) -> Bool {
            operators += 1
            if stopped || operators > PDFPageFacts.maxOperators || (operators % 256 == 0 && Date() > deadline) {
                stopped = true
                CGPDFScannerStop(scanner)
                return false
            }
            return true
        }

        func place() {
            let r = CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm)
            if r.width.isFinite, r.height.isFinite, !r.isNull { placements.append(r) }
        }

        func run() {
            guard let own = PDFBudget.textContentBytes(page) else { return }
            budget -= own
            guard let table = CGPDFOperatorTableCreate() else { return }
            defer { CGPDFOperatorTableRelease(table) }
            self.table = table
            func me(_ info: UnsafeMutableRawPointer?) -> ImageScan? {
                info.map { Unmanaged<ImageScan>.fromOpaque($0).takeUnretainedValue() }
            }
            CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
                guard let s = me(info), s.step(scanner) else { return }
                if s.stack.count < 1024 { s.stack.append(s.ctm) }
            }
            CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
                guard let s = me(info), s.step(scanner) else { return }
                if let t = s.stack.popLast() { s.ctm = t }
            }
            CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
                guard let s = me(info), s.step(scanner) else { return }
                var v = [CGPDFReal](repeating: 0, count: 6)
                for i in (0..<6).reversed() { guard CGPDFScannerPopNumber(scanner, &v[i]) else { return } }
                let m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
                s.ctm = m.concatenating(s.ctm)
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                guard let s = me(info), s.step(scanner) else { return }
                var name: UnsafePointer<CChar>?
                guard CGPDFScannerPopName(scanner, &name), let name else { return }
                s.drawXObject(name, scanner: scanner)
            }
            // CoreGraphics reports an inline image (`BI … ID … EI`) as one `EI` operator.
            CGPDFOperatorTableSetCallback(table, "EI") { scanner, info in
                guard let s = me(info), s.step(scanner) else { return }
                s.place()
            }
            let content = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(content) }
            let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
            defer { CGPDFScannerRelease(scanner) }
            CGPDFScannerScan(scanner)
        }

        func drawXObject(_ name: UnsafePointer<CChar>, scanner: CGPDFScannerRef) {
            let content = CGPDFScannerGetContentStream(scanner)
            var stream: CGPDFStreamRef?
            guard let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype else { return }
            if strcmp(subtype, "Image") == 0 { place(); return }
            guard strcmp(subtype, "Form") == 0, let table, activeForms.count < PDFBudget.maxResourceDepth,
                  !activeForms.contains(stream.rawValue), let worst = PDFBudget.worstCase(stream), worst <= budget else { return }
            budget -= worst
            var matrix = CGAffineTransform.identity
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "Matrix", &array), let array, CGPDFArrayGetCount(array) == 6 {
                var v = [CGPDFReal](repeating: 0, count: 6)
                var ok = true
                for i in 0..<6 where !CGPDFArrayGetNumber(array, i, &v[i]) { ok = false }
                if ok { matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]) }
            }
            var own: CGPDFDictionaryRef?
            let resources = CGPDFDictionaryGetDictionary(dict, "Resources", &own) ? own : nil
            let formContent = CGPDFContentStreamCreateWithStream(stream, resources ?? dict, content)
            defer { CGPDFContentStreamRelease(formContent) }
            let sub = CGPDFScannerCreate(formContent, table, Unmanaged.passUnretained(self).toOpaque())
            defer { CGPDFScannerRelease(sub) }
            let saved = (ctm, stack.count)
            ctm = matrix.concatenating(ctm)
            activeForms.insert(stream.rawValue)
            CGPDFScannerScan(sub)
            activeForms.remove(stream.rawValue)
            ctm = saved.0
            stack.removeLast(max(0, stack.count - saved.1))
        }
    }
}
