import Foundation
import CoreGraphics

/// Text of PDF pages for search (docs/SPEC.md "PDF"). CoreGraphics reads the file (`CGPDFScanner`); the Kotlin core
/// ports the same rules over its own parser (Lienzo's PdfReader) so both give the same text (conformance/pdf/).
///
/// Per page (content streams of the page and of the Form XObjects it draws, see `PageCollector.drawForm`):
/// - Strings of `Tj`, `TJ`, `'` and `"` are decoded with the current font (`Tf`, looked up in the page's resources,
///   inherited from the page tree): its `ToUnicode` CMap when it has one within `PDFBudget` (codes 1 byte for simple
///   fonts, the codespace width for composite ones, 2 by default; unmapped codes dropped); a simple font without one
///   by its `/Encoding` (`SimpleEncoding`: windows-1252, Mac OS Roman or Adobe standard — the default of a font
///   without one is windows-1252 for TrueType, standard otherwise — plus `/Differences` glyph names, `glyphText`); a
///   composite font without one gives nothing. In `TJ`, a number below −200 adds a space.
/// - A new line starts on `T*`, `'`, `"`; on `Td`/`TD` with |ty| > tolerance(1); on `Tm` whose f differs from the
///   line's y by more than tolerance(√(c² + d²)). tolerance(k) = max(0.01, 0.5 × |last Tf size| × k). The line's y is
///   tracked through the text matrix (`BT` → 0 with scale 1; `Td`/`TD` → + ty × the current `Tm`'s d; `Tm` → f, its d
///   the new scale; unknown after `T*`, `'`, `"`, when any `Tm` starts a new line). A heuristic, not layout:
///   superscripts and accents stay on their line.
/// - Text objects continue lines (review round 5): `BT` resets the matrix but not the line. The first placement of
///   a text object (`Td`/`TD` → y = ty, `Tm` → y = f, or text shown before any → y = 0) is compared with the y the
///   line had before the `BT`, with the same tolerance: farther starts a new line, else the object continues the
///   line after a space (unless the line already ends in one). PDFs that write each word (Quartz) or each style run
///   (CoreGraphics, so Libreta's own exports) as its own `BT … ET` at an absolute `Tm` keep their lines whole.
///   Without a known previous y (the page's first object, or after `T*`, `'`, `"`) the rules above apply.
/// - Word gaps (review round 6): whether a text object continuing the line, or a `Td`/`TD`/`Tm` move along the line
///   inside an object, starts a new word is decided when its text is shown (`resolveGap`): with the horizontal
///   position known (unrotated matrices, fonts whose advance widths are read, `GlyphWidths`; advances follow `Tc`,
///   `Tw`, `Tz`, saved by `q` and restored by `Q`, and `TJ` adjustments) a gap over 0.15 em or under −0.5 em is a
///   space and anything closer joins the word (Quartz draws ligatures and kerned runs as objects of their own);
///   unknown, a new object is a space and a move is nothing (the rules before). Nothing is added after a space.
/// - Form XObjects (review round 6; scanned books keep their OCR text layer in them): `Do` of a form reads its content
///   with these rules as its own block of lines (`drawForm`), with its `/Resources`, else those of the content that
///   draws it. Text is read whatever its rendering mode (OCR layers are invisible, `3 Tr`).
/// - Lines are cleaned (`clean`: whitespace runs → one space, control characters dropped, trimmed); empty lines are
///   dropped; the page text is its lines joined by `\n`, cut at `maxPageCharacters` Unicode scalars.
/// - A page whose content streams' worst case exceeds `PDFBudget.maxContentBytes` gives "". At most
///   `maxTextOperatorsPerPage` text operators are read per page. Once `maxDocumentCharacters` scalars have been
///   collected, or after `deadline` seconds, the remaining pages give "".
public enum PDFTextExtractor {
    public static let maxPageCharacters = 65_536
    public static let maxDocumentCharacters = 8 << 20
    public static let maxTextOperatorsPerPage = 200_000
    /// Seconds a whole document may take.
    public static let deadline: TimeInterval = 30

    /// Plain text of every page (index = page index), for search. Throws `invalid` (Spanish message, as
    /// `PDFImporter.inspect`) when the data is not a PDF that opens.
    public static func pageTexts(data: Data) throws -> [String] {
        let doc = try PDFImporter.open(data)
        return pageTexts(document: doc)
    }

    /// Text of every page of an open document.
    public static func pageTexts(document doc: CGPDFDocument, deadline seconds: TimeInterval = deadline) -> [String] {
        pageTexts(document: doc, deadline: seconds, pageCharacters: maxPageCharacters, documentCharacters: maxDocumentCharacters)
    }

    /// `pageTexts` with other limits (A1): `perDocumentSeconds` is the deadline of the whole run,
    /// `perPageCharacters` / `perDocumentCharacters` the caps (`perPageSeconds` is a session's: see `session`).
    @_spi(Lecturas) public static func pageTexts(document doc: CGPDFDocument, limits: ExtractionLimits) -> [String] {
        pageTexts(document: doc, deadline: limits.perDocumentSeconds, pageCharacters: limits.perPageCharacters,
                  documentCharacters: limits.perDocumentCharacters)
    }

    static func pageTexts(document doc: CGPDFDocument, deadline seconds: TimeInterval, pageCharacters: Int,
                          documentCharacters: Int) -> [String] {
        let state = DocumentState(deadline: Date().addingTimeInterval(seconds))
        state.pageCharacterCap = pageCharacters
        var out: [String] = []
        out.reserveCapacity(doc.numberOfPages)
        for i in 0..<doc.numberOfPages {
            guard !state.expired, state.characters < documentCharacters, let page = doc.page(at: i + 1) else {
                out.append("")
                continue
            }
            let text = autoreleasepool { pageText(page, state: state) }
            state.characters += text.unicodeScalars.count
            out.append(text)
        }
        return out
    }

    /// Shared by the pages of one document: CMap budgets, decoders by font dictionary, the deadline.
    final class DocumentState {
        var cmapBytes = 0
        var cmapEntries = 0
        var characters = 0
        var decoders: [OpaquePointer: FontDecoder] = [:]
        /// Positioned text (A3): glyph metrics by font dictionary.
        var metrics: [OpaquePointer: GlyphMetrics] = [:]
        var deadline: Date
        var expired = false
        /// Scalars a page may hold (`maxPageCharacters`, or `ExtractionLimits.perPageCharacters`).
        var pageCharacterCap = PDFTextExtractor.maxPageCharacters
        /// Extraction sessions (A2): every font's CMap is budgeted on its own (fresh byte and entry counters), so a
        /// decoder depends only on its font object and can be shared by every page whatever the order.
        var perFontBudgets = false
        /// Set from any thread by `PDFExtractionSession.cancel()`; read between operators.
        let cancelFlag: PDFCancelFlag?

        init(deadline: Date, cancelFlag: PDFCancelFlag? = nil) {
            self.deadline = deadline
            self.cancelFlag = cancelFlag
        }

        func checkDeadline() -> Bool {
            if !expired && (Date() > deadline || cancelFlag?.isSet == true) { expired = true }
            return expired
        }
    }

    static func pageText(_ page: CGPDFPage, state: DocumentState) -> String {
        collect(page, state: state, positioned: false)?.text ?? ""
    }

    /// Text and quads of a page (A3). Same scan as `pageText`, so `text` is the same string.
    static func positionedPageText(_ page: CGPDFPage, state: DocumentState) -> PositionedPageText {
        guard let c = collect(page, state: state, positioned: true), let g = c.geometry else { return .empty }
        return g.result(text: c.text)
    }

    /// Scans one page. `positioned` also places every glyph (`PageCollector.geometry`). nil for pages whose content
    /// exceeds the budget or that cannot be scanned.
    static func collect(_ page: CGPDFPage, state: DocumentState, positioned: Bool) -> PageCollector? {
        guard let contentBytes = PDFBudget.textContentBytes(page) else { return nil }
        let collector = PageCollector(state: state)
        if positioned { collector.geometry = PageGeometry(display: displayTransform(page)) }
        collector.formBudget = PDFBudget.maxContentBytes - contentBytes
        collector.resources = page.dictionary.flatMap { PDFBudget.inheritedResources($0) }
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        defer { CGPDFOperatorTableRelease(table) }
        collector.table = table
        func me(_ info: UnsafeMutableRawPointer?) -> PageCollector? {
            info.map { Unmanaged<PageCollector>.fromOpaque($0).takeUnretainedValue() }
        }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            var size: CGPDFReal = 0
            _ = CGPDFScannerPopNumber(scanner, &size)
            c.fontSize = size.isFinite ? abs(size) : 0
            c.geometry?.fontSize = size.isFinite ? Double(size) : 0
            var name: UnsafePointer<CChar>?
            if CGPDFScannerPopName(scanner, &name), let name { c.setFont(name, scanner: scanner) }
        }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            _ = c.placeObject(y: 0, scale: 1)
            c.show(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "'") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            c.objectStart = false
            c.newline(); c.lineY = nil; c.unknownPosition()
            c.geometry?.nextLine()
            c.show(scanner)
        }
        CGPDFOperatorTableSetCallback(table, "\"") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            c.objectStart = false
            c.newline(); c.lineY = nil; c.unknownPosition()
            var str: CGPDFStringRef?
            guard CGPDFScannerPopString(scanner, &str), let str else { return }
            // aw ac string ": the spacings are set before the string is shown.
            var ac: CGPDFReal = 0, aw: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &ac), ac.isFinite { c.charSpacing = ac }
            if CGPDFScannerPopNumber(scanner, &aw), aw.isFinite { c.wordSpacing = aw }
            c.geometry?.nextLine()
            c.show(str)
        }
        CGPDFOperatorTableSetCallback(table, "BT") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            // An empty object in between (BT … ET BT) keeps the line of the one before.
            if !c.objectStart { c.previousY = c.lineY }
            c.objectStart = true
            c.lineY = 0
            c.scaleY = 1
            c.setMatrix(a: 1, b: 0, c: 0, e: 0)
            c.geometry?.beginText()
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            _ = c.placeObject(y: 0, scale: 1)
            var array: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner, &array), let array else { return }
            for i in 0..<CGPDFArrayGetCount(array) {
                var str: CGPDFStringRef?
                var num: CGPDFReal = 0
                if CGPDFArrayGetString(array, i, &str), let str {
                    c.show(str)
                } else if CGPDFArrayGetNumber(array, i, &num) {
                    if num < -200 { c.insert(" ") }
                    c.adjust(num)
                    if num.isFinite { c.geometry?.adjust(Double(num), horizontalScale: Double(c.horizontalScale)) }
                }
            }
        }
        /// `Td` / `TD` (`TD` also sets the leading to −ty).
        func move(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, setsLeading: Bool) {
            guard let c = me(info), c.step(scanner) else { return }
            var ty: CGPDFReal = 0, tx: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &ty), ty.isFinite else { return }
            let hasX = CGPDFScannerPopNumber(scanner, &tx) && tx.isFinite
            if let g = c.geometry {
                if setsLeading { g.leading = -Double(ty) }
                g.moveLine(hasX ? Double(tx) : 0, Double(ty))
            }
            // After BT the matrix is the identity: the object's first line is at y = ty.
            let judged = c.placeObject(y: ty, scale: 1)
            if !judged, abs(ty) > c.tolerance(scale: 1) { c.newline() }
            c.lineY = c.lineY.map { $0 + ty * c.scaleY }
            c.moveLine(tx: hasX ? tx : nil, ty: ty)
            if !judged { c.moved() }
        }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, info in move(scanner, info, setsLeading: false) }
        CGPDFOperatorTableSetCallback(table, "TD") { scanner, info in move(scanner, info, setsLeading: true) }
        CGPDFOperatorTableSetCallback(table, "T*") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            c.objectStart = false
            c.newline()
            c.lineY = nil
            c.unknownPosition()
            c.geometry?.nextLine()
        }
        CGPDFOperatorTableSetCallback(table, "Tm") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0, cc: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &f), CGPDFScannerPopNumber(scanner, &e), CGPDFScannerPopNumber(scanner, &d),
                  CGPDFScannerPopNumber(scanner, &cc), f.isFinite, d.isFinite, cc.isFinite else { return }
            let hasAB = CGPDFScannerPopNumber(scanner, &b) && CGPDFScannerPopNumber(scanner, &a)
            let scale = (cc * cc + d * d).squareRoot()
            let judged = c.placeObject(y: f, scale: scale)
            if !judged, c.lineY.map({ abs($0 - f) > c.tolerance(scale: scale) }) ?? true { c.newline() }
            c.lineY = f
            c.scaleY = d
            if hasAB { c.setMatrix(a: a, b: b, c: cc, e: e) } else { c.unknownPosition() }
            if hasAB, e.isFinite, a.isFinite, b.isFinite {
                c.geometry?.setMatrix(AffineTransform(a: Double(a), b: Double(b), c: Double(cc), d: Double(d), tx: Double(e), ty: Double(f)))
            }
            if !judged { c.moved() }
        }
        CGPDFOperatorTableSetCallback(table, "Tc") { scanner, info in
            guard let c = me(info) else { return }
            var v: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &v), v.isFinite { c.charSpacing = v }
        }
        CGPDFOperatorTableSetCallback(table, "Tw") { scanner, info in
            guard let c = me(info) else { return }
            var v: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &v), v.isFinite { c.wordSpacing = v }
        }
        CGPDFOperatorTableSetCallback(table, "Tz") { scanner, info in
            guard let c = me(info) else { return }
            var v: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &v), v.isFinite { c.horizontalScale = v / 100 }
        }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let c = me(info) else { return }
            c.save()
            c.geometry?.save()
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let c = me(info) else { return }
            c.restore()
            c.geometry?.restore()
        }
        if positioned {
            // Geometry only (A3): not counted as text operators, so the text scan is unchanged.
            CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
                guard let c = me(info), let g = c.geometry else { return }
                var v = [CGPDFReal](repeating: 0, count: 6)
                for k in (0..<6).reversed() { guard CGPDFScannerPopNumber(scanner, &v[k]), v[k].isFinite else { return } }
                g.ctm = AffineTransform(a: Double(v[0]), b: Double(v[1]), c: Double(v[2]), d: Double(v[3]), tx: Double(v[4]), ty: Double(v[5]))
                    .concatenating(g.ctm)
            }
            CGPDFOperatorTableSetCallback(table, "TL") { scanner, info in
                guard let c = me(info), let g = c.geometry else { return }
                var v: CGPDFReal = 0
                if CGPDFScannerPopNumber(scanner, &v), v.isFinite { g.leading = Double(v) }
            }
            CGPDFOperatorTableSetCallback(table, "Ts") { scanner, info in
                guard let c = me(info), let g = c.geometry else { return }
                var v: CGPDFReal = 0
                if CGPDFScannerPopNumber(scanner, &v), v.isFinite { g.rise = Double(v) }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let c = me(info), c.step(scanner) else { return }
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            c.drawForm(name, scanner: scanner)
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(collector).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
        collector.newline()
        return collector
    }

    /// Collects the lines of one page.
    final class PageCollector {
        let state: DocumentState
        var lines: [String] = []
        var characters = 0
        var current = ""
        var decoder: FontDecoder?
        /// y of the text line matrix as far as it is known (BT: 0; Td/TD: + ty; Tm: f; T*, ', ": unknown).
        var lineY: CGFloat?
        /// d of the current text matrix (1 after BT): Td's ty × scaleY moves `lineY`.
        var scaleY: CGFloat = 1
        /// Size of the last `Tf` (text space).
        var fontSize: CGFloat = 0
        /// A `BT` was read and nothing placed or showed text since.
        var objectStart = false
        /// `lineY` when that `BT` was read: the line a new text object may continue.
        var previousY: CGFloat?

        // Horizontal position (review round 6), in the space of the text matrices: known only for unrotated text
        // (b = 0) and fonts whose widths are known.
        /// x of the text line matrix (BT: 0; Tm: e; Td/TD: + tx·a + ty·c; T*, ', ": unknown).
        var lineX: CGFloat?
        /// x where the next glyph goes (the line's x plus the advances shown since), nil when unknown.
        var textX: CGFloat?
        /// x where the last text shown ended, nil when unknown.
        var endX: CGFloat?
        /// a, b, c of the current text matrix.
        var tmA: CGFloat = 1, tmB: CGFloat = 0, tmC: CGFloat = 0
        /// `Tc`, `Tw`, `Tz` ÷ 100 (graphics state: saved by `q`, restored by `Q`).
        var charSpacing: CGFloat = 0, wordSpacing: CGFloat = 0, horizontalScale: CGFloat = 1
        var savedStates: [(CGFloat, CGFloat, CGFloat)] = []
        /// What decides the separator before the next text shown: a text object continuing the line (a space unless
        /// the glyphs touch), or a move inside an object along the line (nothing unless there is a gap).
        enum Pending { case object, move }
        var pending: Pending?

        // Form XObjects (review round 6).
        var table: CGPDFOperatorTableRef?
        /// Resources of the content being read (a form without its own uses these).
        var resources: CGPDFDictionaryRef?
        /// Worst-case bytes the forms of this page may still decode (`PDFBudget.maxContentBytes` minus the page's own).
        var formBudget = 0
        var activeForms = Set<OpaquePointer>()
        /// Positioned text (A3): nil unless asked for.
        var geometry: PageGeometry?

        /// Text the extractor adds (word gaps): no quad.
        func insert(_ s: String) {
            current += s
            geometry?.current.append(contentsOf: Array(repeating: nil, count: s.utf16.count))
        }

        /// The first placement of a text object at `y` (scale of the new matrix): true when it was judged against
        /// the line before its `BT` (a new line, or the same line continued: the separator is decided when text is
        /// shown, `resolveGap`); false when it is not the first placement or there was no known line (the usual
        /// rules then apply).
        func placeObject(y: CGFloat, scale: CGFloat) -> Bool {
            guard objectStart else { return false }
            objectStart = false
            guard let previousY else { return false }
            if abs(y - previousY) > tolerance(scale: scale) {
                newline()
            } else {
                pending = .object
            }
            return true
        }

        /// A move inside a text object that kept the line (Td/TD/Tm).
        func moved() {
            if pending == nil { pending = .move }
        }

        /// Separator owed before the text about to be shown. With both ends known, the glyphs are apart when the gap
        /// from where the last text ended to where this starts is over 0.15 em or under −0.5 em (em = font size × the
        /// matrix's horizontal scale): then a space, else nothing (a ligature or a kerned run drawn as its own object
        /// joins its word). With an end unknown: a space for a new object on the line, nothing for a move.
        func resolveGap() {
            guard let kind = pending else { return }
            pending = nil
            guard let last = current.unicodeScalars.last, !PDFTextExtractor.isSpace(last.value) else { return }
            let apart: Bool
            if let end = endX, let start = textX {
                let em = fontSize * abs(tmA)
                let gap = start - end
                apart = gap > 0.15 * em || gap < -0.5 * em
            } else {
                apart = kind == .object
            }
            if apart { insert(" ") }
        }

        func setMatrix(a: CGFloat, b: CGFloat, c: CGFloat, e: CGFloat) {
            tmA = a; tmB = b; tmC = c
            lineX = a.isFinite && b == 0 && c.isFinite && e.isFinite ? e : nil
            textX = lineX
        }

        /// After T*, ', " (the leading is not tracked) or a matrix that could not be read.
        func unknownPosition() {
            lineX = nil
            textX = nil
        }

        func moveLine(tx: CGFloat?, ty: CGFloat) {
            if let x = lineX, let tx {
                let nx = x + tx * tmA + ty * tmC
                lineX = nx.isFinite ? nx : nil
            } else {
                lineX = nil
            }
            textX = lineX
        }

        /// A `TJ` number: moves the pen back by n/1000 em (horizontally scaled).
        func adjust(_ n: CGFloat) {
            guard let x = textX else { return }
            let nx = x - n / 1000 * fontSize * horizontalScale * tmA
            textX = nx.isFinite ? nx : nil
        }

        func save() {
            if savedStates.count < 64 { savedStates.append((charSpacing, wordSpacing, horizontalScale)) }
        }

        func restore() {
            guard let s = savedStates.popLast() else { return }
            (charSpacing, wordSpacing, horizontalScale) = s
        }

        /// Vertical moves up to half the font size (× the matrix's vertical scale `scale`) stay on the line:
        /// superscripts, subscripts and accents placed apart. At least 0.01.
        func tolerance(scale: CGFloat) -> CGFloat { max(0.01, 0.5 * fontSize * abs(scale)) }
        var operators = 0
        var full = false

        init(state: DocumentState) { self.state = state }

        var text: String {
            let joined = lines.joined(separator: "\n")
            let scalars = joined.unicodeScalars
            guard scalars.count > state.pageCharacterCap else { return joined }
            var out = String.UnicodeScalarView()
            out.append(contentsOf: scalars.prefix(state.pageCharacterCap))
            return String(out)
        }

        /// Counts one text operator; false (and the scan stops) past the page's operator cap, the page's character
        /// cap or the deadline.
        func step(_ scanner: CGPDFScannerRef) -> Bool {
            operators += 1
            if full || operators > maxTextOperatorsPerPage || (operators % 256 == 0 && state.checkDeadline()) || state.expired {
                CGPDFScannerStop(scanner)
                return false
            }
            return true
        }

        func newline() {
            defer { current = ""; pending = nil; geometry?.current.removeAll(keepingCapacity: true) }
            guard !full else { return }
            let line: String
            if let g = geometry {
                let (l, q) = PDFTextExtractor.cleanPositioned(current, g.current)
                line = l
                if !l.isEmpty { g.lines.append(q) }
            } else {
                line = PDFTextExtractor.clean(current)
            }
            guard !line.isEmpty else { return }
            lines.append(line)
            // Lines plus their separators.
            characters += line.unicodeScalars.count + 1
            if characters > state.pageCharacterCap { full = true }
        }

        func show(_ scanner: CGPDFScannerRef) {
            var str: CGPDFStringRef?
            guard CGPDFScannerPopString(scanner, &str), let str else { return }
            show(str)
        }

        func show(_ str: CGPDFStringRef) {
            resolveGap()
            append(bytes(str))
        }

        /// Text of a string shown with the current font, and the pen moved past it.
        func append(_ bytes: [UInt8]) {
            let d = decoder ?? FontDecoder.simple
            if let g = geometry {
                for (code, length, text) in d.codes(bytes, compositeBytes: g.metrics.compositeCodeBytes) {
                    current += text
                    g.current.append(contentsOf: g.glyph(code: code, length: length, text: text, charSpacing: Double(charSpacing),
                                                         wordSpacing: Double(wordSpacing), horizontalScale: Double(horizontalScale)))
                }
            } else {
                current += d.decode(bytes)
            }
            if let x = textX, let w = d.advance(bytes, size: fontSize, charSpacing: charSpacing, wordSpacing: wordSpacing) {
                let nx = x + w * horizontalScale * tmA
                textX = nx.isFinite ? nx : nil
            } else {
                textX = nil
            }
            endX = textX
        }

        func setFont(_ name: UnsafePointer<CChar>, scanner: CGPDFScannerRef) {
            let content = CGPDFScannerGetContentStream(scanner)
            var font: CGPDFDictionaryRef?
            guard let object = CGPDFContentStreamGetResource(content, "Font", name),
                  CGPDFObjectGetValue(object, .dictionary, &font), let font else {
                decoder = nil
                geometry?.metrics = .unknown
                return
            }
            if let g = geometry {
                if let m = state.metrics[font.rawValue] {
                    g.metrics = m
                } else {
                    let m = GlyphMetrics(font: font)
                    state.metrics[font.rawValue] = m
                    g.metrics = m
                }
            }
            if let d = state.decoders[font.rawValue] { decoder = d; return }
            var ownBytes = 0, ownEntries = 0
            let d = state.perFontBudgets
                ? FontDecoder(font: font, cmapBytes: &ownBytes, cmapEntries: &ownEntries)
                : FontDecoder(font: font, cmapBytes: &state.cmapBytes, cmapEntries: &state.cmapEntries)
            state.decoders[font.rawValue] = d
            decoder = d
        }

        func bytes(_ str: CGPDFStringRef) -> [UInt8] {
            guard let ptr = CGPDFStringGetBytePtr(str) else { return [] }
            return Array(UnsafeBufferPointer(start: ptr, count: CGPDFStringGetLength(str)))
        }

        /// `Do` of a Form XObject (review round 6: scanned books keep their OCR text layer in one): its content is read
        /// with the same rules, as its own block of lines, with its `/Resources` (else those of the content that
        /// draws it). Skipped: other XObjects, forms already being read (cycles), nesting past
        /// `PDFBudget.maxResourceDepth`, and forms whose worst-case size does not fit what is left of the page's
        /// `PDFBudget.maxContentBytes` (each drawing counts). The font, spacings and text position are restored after.
        func drawForm(_ name: UnsafePointer<CChar>, scanner: CGPDFScannerRef) {
            guard let table, activeForms.count < PDFBudget.maxResourceDepth else { return }
            let content = CGPDFScannerGetContentStream(scanner)
            var stream: CGPDFStreamRef?
            guard let object = CGPDFContentStreamGetResource(content, "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, strcmp(subtype, "Form") == 0,
                  !activeForms.contains(stream.rawValue),
                  let worst = PDFBudget.worstCase(stream), worst <= formBudget else { return }
            formBudget -= worst
            var own: CGPDFDictionaryRef?
            let formResources = CGPDFDictionaryGetDictionary(dict, "Resources", &own) ? own : resources
            let formContent = CGPDFContentStreamCreateWithStream(stream, formResources ?? dict, content)
            defer { CGPDFContentStreamRelease(formContent) }
            let sub = CGPDFScannerCreate(formContent, table, Unmanaged.passUnretained(self).toOpaque())
            defer { CGPDFScannerRelease(sub) }
            let saved = (decoder, fontSize, resources, savedStates.count, charSpacing, wordSpacing, horizontalScale)
            enterBlock()
            activeForms.insert(stream.rawValue)
            resources = formResources
            // Geometry (A3): the form runs with CTM = /Matrix × CTM; everything is restored after it.
            let geo = geometry.map { g in (g.ctm, g.tm, g.tlm, g.leading, g.rise, g.fontSize, g.metrics, g.stack.count) }
            if let g = geometry {
                var m: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(dict, "Matrix", &m), let m, CGPDFArrayGetCount(m) == 6 {
                    var v = [Double]()
                    for k in 0..<6 { if let x = GlyphMetrics.number(m, k) { v.append(x) } }
                    if v.count == 6 {
                        g.ctm = AffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(g.ctm)
                    }
                }
            }
            CGPDFScannerScan(sub)
            activeForms.remove(stream.rawValue)
            if let g = geometry, let geo {
                (g.ctm, g.tm, g.tlm, g.leading, g.rise, g.fontSize, g.metrics) = (geo.0, geo.1, geo.2, geo.3, geo.4, geo.5, geo.6)
                g.stack.removeLast(max(0, g.stack.count - geo.7))
            }
            (decoder, fontSize, resources) = (saved.0, saved.1, saved.2)
            savedStates.removeLast(max(0, savedStates.count - saved.3))
            (charSpacing, wordSpacing, horizontalScale) = (saved.4, saved.5, saved.6)
            enterBlock()
        }

        /// A form starts and ends a block: a new line, no known line or position, no text object open.
        func enterBlock() {
            newline()
            lineY = nil; previousY = nil; objectStart = false
            lineX = nil; textX = nil; endX = nil
            scaleY = 1; tmA = 1; tmB = 0; tmC = 0
        }
    }

    // MARK: Cleaning

    /// Whitespace for `clean`: U+0009–U+000D, U+0020, U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028, U+2029,
    /// U+202F, U+205F, U+3000.
    static func isSpace(_ v: UInt32) -> Bool {
        switch v {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// Dropped by `clean`: other C0 controls, DEL, C1 controls, U+200B (zero width space), U+FEFF, U+FFFD.
    static func isDropped(_ v: UInt32) -> Bool {
        switch v {
        case 0x00...0x1F, 0x7F...0x9F, 0x200B, 0xFEFF, 0xFFFD: return true
        default: return false
        }
    }

    /// Latin ligatures spelled out (U+FB00–U+FB06), so «ﬁ» matches a search for «fi».
    static let ligatures: [UInt32: String] = [0xFB00: "ff", 0xFB01: "fi", 0xFB02: "fl", 0xFB03: "ffi", 0xFB04: "ffl", 0xFB05: "st", 0xFB06: "st"]

    /// A line of PDF text cleaned for search: whitespace runs (`isSpace`) become one space, `isDropped` characters
    /// are removed, ligatures U+FB00–U+FB06 spelled out, leading and trailing spaces trimmed.
    public static func clean(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for u in s.unicodeScalars {
            if isSpace(u.value) { pendingSpace = !out.isEmpty; continue }
            if isDropped(u.value) { continue }
            if pendingSpace { out.append(" "); pendingSpace = false }
            if let lig = ligatures[u.value] { out.append(contentsOf: lig.unicodeScalars) } else { out.append(u) }
        }
        return String(out)
    }

    /// windows-1252 → Unicode for bytes 0x80–0x9F (the five undefined bytes map to the same code point, a C1
    /// control that `clean` drops); every other byte is Latin-1.
    static let cp1252High: [UInt32] = [
        0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
        0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
    ]

    public static func cp1252(_ bytes: [UInt8]) -> String {
        var out = String.UnicodeScalarView()
        for b in bytes {
            let v = (0x80...0x9F).contains(b) ? cp1252High[Int(b) - 0x80] : UInt32(b)
            out.append(Unicode.Scalar(v)!)
        }
        return String(out)
    }

    /// Base encodings of simple fonts without ToUnicode.
    enum SimpleEncoding: Equatable {
        case winAnsi, macRoman, standard

        /// `MacRomanEncoding` → Mac OS Roman; `StandardEncoding` → Adobe standard; every other name (WinAnsi,
        /// MacExpert, PDFDoc, unknown) → windows-1252.
        init(name: String) {
            switch name {
            case "MacRomanEncoding": self = .macRoman
            case "StandardEncoding": self = .standard
            default: self = .winAnsi
            }
        }

        /// The default of a simple font without `/Encoding` (or with a dictionary without `/BaseEncoding`):
        /// windows-1252 for `TrueType`, Adobe standard for the rest (`Type1`, `MMType1`, `Type3`), as viewers do.
        init(defaultFor subtype: String?) { self = subtype == "TrueType" ? .winAnsi : .standard }

        /// Text of a code: windows-1252 (`cp1252`), Mac OS Roman (`macRomanHigh` above 0x7F), Adobe standard (ASCII
        /// but 0x27 ’ and 0x60 ‘; `standardHigh` glyph names above 0x7F; undefined codes give "").
        func text(_ b: UInt8) -> String {
            switch self {
            case .winAnsi:
                let v = (0x80...0x9F).contains(b) ? PDFTextExtractor.cp1252High[Int(b) - 0x80] : UInt32(b)
                return Unicode.Scalar(v).map { String(Character($0)) } ?? ""
            case .macRoman:
                let v = b >= 0x80 ? PDFTextExtractor.macRomanHigh[Int(b) - 0x80] : UInt32(b)
                return Unicode.Scalar(v).map { String(Character($0)) } ?? ""
            case .standard:
                switch b {
                case 0x27: return "\u{2019}"
                case 0x60: return "\u{2018}"
                case 0x00..<0x80: return String(Character(Unicode.Scalar(b)))
                default: return PDFTextExtractor.standardHigh[b].map { PDFTextExtractor.glyphText($0) } ?? ""
                }
            }
        }
    }

    /// Adobe StandardEncoding above 0x7F (glyph names).
    static let standardHigh: [UInt8: String] = [
        0xA1: "exclamdown", 0xA2: "cent", 0xA3: "sterling", 0xA4: "fraction", 0xA5: "yen", 0xA6: "florin", 0xA7: "section",
        0xA8: "currency", 0xA9: "quotesingle", 0xAA: "quotedblleft", 0xAB: "guillemotleft", 0xAC: "guilsinglleft",
        0xAD: "guilsinglright", 0xAE: "fi", 0xAF: "fl", 0xB1: "endash", 0xB2: "dagger", 0xB3: "daggerdbl",
        0xB4: "periodcentered", 0xB6: "paragraph", 0xB7: "bullet", 0xB8: "quotesinglbase", 0xB9: "quotedblbase",
        0xBA: "quotedblright", 0xBB: "guillemotright", 0xBC: "ellipsis", 0xBD: "perthousand", 0xBF: "questiondown",
        0xC1: "grave", 0xC2: "acute", 0xC3: "circumflex", 0xC4: "tilde", 0xC5: "macron", 0xC6: "breve", 0xC7: "dotaccent",
        0xC8: "dieresis", 0xCA: "ring", 0xCB: "cedilla", 0xCD: "hungarumlaut", 0xCE: "ogonek", 0xCF: "caron",
        0xD0: "emdash", 0xE1: "AE", 0xE3: "ordfeminine", 0xE8: "Lslash", 0xE9: "Oslash", 0xEA: "OE", 0xEB: "ordmasculine",
        0xF1: "ae", 0xF5: "dotlessi", 0xF8: "lslash", 0xF9: "oslash", 0xFA: "oe", 0xFB: "germandbls",
    ]

    /// Text of a glyph name (`/Differences`): `glyphNames` (the Adobe names of ASCII, Latin-1, windows-1252 and Mac
    /// OS Roman characters and common ligatures), `uniXXXX…` (groups of 4 hex digits), `uXXXX`–`uXXXXXX`; a name with a
    /// suffix (`a.sc`) is its base; a ligature name (`f_f_i`) its parts; anything else gives "".
    static func glyphText(_ name: String, depth: Int = 0) -> String {
        if let t = glyphNames[name] { return t }
        func hexScalars(_ h: Substring, group: Int) -> String? {
            guard !h.isEmpty, h.count % group == 0, h.allSatisfy(\.isHexDigit) else { return nil }
            var out = String.UnicodeScalarView()
            var i = h.startIndex
            while i < h.endIndex {
                let j = h.index(i, offsetBy: group)
                guard let v = UInt32(h[i..<j], radix: 16), let u = Unicode.Scalar(v) else { return nil }
                out.append(u)
                i = j
            }
            return String(out)
        }
        if name.hasPrefix("uni"), let t = hexScalars(name.dropFirst(3), group: 4) { return t }
        if name.hasPrefix("u"), (5...7).contains(name.count), let t = hexScalars(name.dropFirst(1), group: name.count - 1) { return t }
        guard depth < 2 else { return "" }
        if let dot = name.firstIndex(of: "."), dot != name.startIndex { return glyphText(String(name[..<dot]), depth: depth + 1) }
        if name.contains("_") { return name.split(separator: "_").map { glyphText(String($0), depth: depth + 1) }.joined() }
        return ""
    }

    static let macRomanHigh: [UInt32] = [
        0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1, 0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
        0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3, 0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
        0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF, 0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
        0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211, 0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
        0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB, 0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
        0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA, 0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
        0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1, 0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
        0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC, 0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7,
    ]
    static let glyphNames: [String: String] = [
        "A": "A", "AE": "\u{C6}", "Aacute": "\u{C1}", "Acircumflex": "\u{C2}", "Adieresis": "\u{C4}",
        "Agrave": "\u{C0}", "Aring": "\u{C5}", "Atilde": "\u{C3}", "B": "B", "C": "C", "Ccedilla": "\u{C7}", "D": "D",
        "Delta": "\u{2206}", "E": "E", "Eacute": "\u{C9}", "Ecircumflex": "\u{CA}", "Edieresis": "\u{CB}",
        "Egrave": "\u{C8}", "Eth": "\u{D0}", "Euro": "\u{20AC}", "F": "F", "G": "G", "H": "H", "I": "I",
        "Iacute": "\u{CD}", "Icircumflex": "\u{CE}", "Idieresis": "\u{CF}", "Igrave": "\u{CC}", "J": "J", "K": "K",
        "L": "L", "Lslash": "\u{141}", "M": "M", "N": "N", "Ntilde": "\u{D1}", "O": "O", "OE": "\u{152}",
        "Oacute": "\u{D3}", "Ocircumflex": "\u{D4}", "Odieresis": "\u{D6}", "Ograve": "\u{D2}", "Ohm": "\u{3A9}",
        "Omega": "\u{3A9}", "Oslash": "\u{D8}", "Otilde": "\u{D5}", "P": "P", "Q": "Q", "R": "R", "S": "S",
        "Scaron": "\u{160}", "T": "T", "Thorn": "\u{DE}", "U": "U", "Uacute": "\u{DA}", "Ucircumflex": "\u{DB}",
        "Udieresis": "\u{DC}", "Ugrave": "\u{D9}", "V": "V", "W": "W", "X": "X", "Y": "Y", "Yacute": "\u{DD}",
        "Ydieresis": "\u{178}", "Z": "Z", "Zcaron": "\u{17D}", "a": "a", "aacute": "\u{E1}", "acircumflex": "\u{E2}",
        "acute": "\u{B4}", "adieresis": "\u{E4}", "ae": "\u{E6}", "agrave": "\u{E0}", "ampersand": "&",
        "approxequal": "\u{2248}", "aring": "\u{E5}", "asciicircum": "^", "asciitilde": "~", "asterisk": "*",
        "at": "@", "atilde": "\u{E3}", "b": "b", "backslash": "\\", "bar": "|", "braceleft": "{", "braceright": "}",
        "bracketleft": "[", "bracketright": "]", "breve": "\u{2D8}", "brokenbar": "\u{A6}", "bullet": "\u{2022}",
        "c": "c", "caron": "\u{2C7}", "ccedilla": "\u{E7}", "cedilla": "\u{B8}", "cent": "\u{A2}",
        "circumflex": "\u{2C6}", "colon": ":", "comma": ",", "copyright": "\u{A9}", "currency": "\u{A4}", "d": "d",
        "dagger": "\u{2020}", "daggerdbl": "\u{2021}", "degree": "\u{B0}", "dieresis": "\u{A8}", "divide": "\u{F7}",
        "dollar": "$", "dotaccent": "\u{2D9}", "dotlessi": "\u{131}", "e": "e", "eacute": "\u{E9}",
        "ecircumflex": "\u{EA}", "edieresis": "\u{EB}", "egrave": "\u{E8}", "eight": "8", "ellipsis": "\u{2026}",
        "emdash": "\u{2014}", "endash": "\u{2013}", "equal": "=", "eth": "\u{F0}", "exclam": "!",
        "exclamdown": "\u{A1}", "f": "f", "ff": "\u{FB00}", "ffi": "\u{FB03}", "ffl": "\u{FB04}", "fi": "\u{FB01}",
        "five": "5", "fl": "\u{FB02}", "florin": "\u{192}", "four": "4", "fraction": "\u{2044}", "g": "g",
        "germandbls": "\u{DF}", "grave": "`", "greater": ">", "greaterequal": "\u{2265}", "guillemotleft": "\u{AB}",
        "guillemotright": "\u{BB}", "guilsinglleft": "\u{2039}", "guilsinglright": "\u{203A}", "h": "h",
        "hungarumlaut": "\u{2DD}", "hyphen": "-", "i": "i", "iacute": "\u{ED}", "icircumflex": "\u{EE}",
        "idieresis": "\u{EF}", "igrave": "\u{EC}", "infinity": "\u{221E}", "integral": "\u{222B}", "j": "j", "k": "k",
        "l": "l", "less": "<", "lessequal": "\u{2264}", "logicalnot": "\u{AC}", "lozenge": "\u{25CA}",
        "lslash": "\u{142}", "m": "m", "macron": "\u{AF}", "minus": "\u{2212}", "mu": "\u{B5}", "mu1": "\u{B5}",
        "multiply": "\u{D7}", "n": "n", "nbspace": "\u{A0}", "nine": "9", "nonbreakingspace": "\u{A0}",
        "notequal": "\u{2260}", "ntilde": "\u{F1}", "numbersign": "#", "o": "o", "oacute": "\u{F3}",
        "ocircumflex": "\u{F4}", "odieresis": "\u{F6}", "oe": "\u{153}", "ogonek": "\u{2DB}", "ograve": "\u{F2}",
        "one": "1", "onehalf": "\u{BD}", "onequarter": "\u{BC}", "onesuperior": "\u{B9}", "ordfeminine": "\u{AA}",
        "ordmasculine": "\u{BA}", "oslash": "\u{F8}", "otilde": "\u{F5}", "p": "p", "paragraph": "\u{B6}",
        "parenleft": "(", "parenright": ")", "partialdiff": "\u{2202}", "percent": "%", "period": ".",
        "periodcentered": "\u{B7}", "perthousand": "\u{2030}", "pi": "\u{3C0}", "plus": "+", "plusminus": "\u{B1}",
        "product": "\u{220F}", "q": "q", "question": "?", "questiondown": "\u{BF}", "quotedbl": "\"",
        "quotedblbase": "\u{201E}", "quotedblleft": "\u{201C}", "quotedblright": "\u{201D}", "quoteleft": "\u{2018}",
        "quoteright": "\u{2019}", "quotesinglbase": "\u{201A}", "quotesingle": "'", "r": "r", "radical": "\u{221A}",
        "registered": "\u{AE}", "ring": "\u{2DA}", "s": "s", "scaron": "\u{161}", "section": "\u{A7}",
        "semicolon": ";", "seven": "7", "sfthyphen": "\u{AD}", "six": "6", "slash": "/", "space": " ",
        "sterling": "\u{A3}", "summation": "\u{2211}", "t": "t", "thorn": "\u{FE}", "three": "3",
        "threequarters": "\u{BE}", "threesuperior": "\u{B3}", "tilde": "\u{2DC}", "trademark": "\u{2122}", "two": "2",
        "twosuperior": "\u{B2}", "u": "u", "uacute": "\u{FA}", "ucircumflex": "\u{FB}", "udieresis": "\u{FC}",
        "ugrave": "\u{F9}", "underscore": "_", "uni00A0": "\u{A0}", "v": "v", "w": "w", "x": "x", "y": "y",
        "yacute": "\u{FD}", "ydieresis": "\u{FF}", "yen": "\u{A5}", "z": "z", "zcaron": "\u{17E}", "zero": "0",
    ]


    /// Advance widths of a font's codes in glyph space (1/1000 em), for the gaps between text runs (review round 6).
    /// Simple fonts (not Type 3): `/Widths` from `/FirstChar` (at most 256), codes outside it `/MissingWidth` of the
    /// descriptor (0 by default); without `/Widths` (or an integer `/FirstChar`) the widths are unknown. Type 0 fonts
    /// with `/Encoding /Identity-H`: 2-byte codes are CIDs; the first descendant's `/W` (`c [w …]` and `c₁ c₂ w`, at
    /// most `maxEntries` codes and `maxItems` items read) and `/DW` (1000 by default); other CMaps are unknown.
    struct GlyphWidths: Equatable {
        static let maxEntries = 65_536
        static let maxItems = 65_536
        var codeBytes = 1
        var table: [UInt32: CGFloat] = [:]
        var defaultWidth: CGFloat = 0

        func width(_ code: UInt32) -> CGFloat { table[code] ?? defaultWidth }

        static func number(_ array: CGPDFArrayRef, _ i: Int) -> CGFloat? {
            var v: CGPDFReal = 0
            return CGPDFArrayGetNumber(array, i, &v) && v.isFinite ? v : nil
        }

        init?(font: CGPDFDictionaryRef, subtype: String?) {
            if subtype == "Type3" { return nil }
            if subtype == "Type0" {
                var encoding: UnsafePointer<CChar>?
                var descendants: CGPDFArrayRef?
                var cid: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetName(font, "Encoding", &encoding), let encoding, strcmp(encoding, "Identity-H") == 0,
                      CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants,
                      CGPDFArrayGetDictionary(descendants, 0, &cid), let cid else { return nil }
                codeBytes = 2
                var dw: CGPDFReal = 0
                defaultWidth = CGPDFDictionaryGetNumber(cid, "DW", &dw) && dw.isFinite ? dw : 1000
                var w: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(cid, "W", &w), let w else { return }
                let count = min(CGPDFArrayGetCount(w), Self.maxItems)
                var i = 0
                parsing: while i < count {
                    var first: CGPDFInteger = 0
                    guard CGPDFArrayGetInteger(w, i, &first), first >= 0, first <= Int(UInt32.max) else { break }
                    var list: CGPDFArrayRef?
                    if i + 1 < count, CGPDFArrayGetArray(w, i + 1, &list), let list {
                        let n = CGPDFArrayGetCount(list)
                        for k in 0..<n {
                            guard table.count < Self.maxEntries, first + k <= Int(UInt32.max) else { break parsing }
                            if let v = Self.number(list, k) { table[UInt32(first + k)] = v }
                        }
                        i += 2
                        continue
                    }
                    var last: CGPDFInteger = 0
                    guard i + 2 < count, CGPDFArrayGetInteger(w, i + 1, &last), last >= first, last <= Int(UInt32.max),
                          let v = Self.number(w, i + 2) else { break }
                    guard last - first < Self.maxEntries - table.count else { break }
                    for c in first...last { table[UInt32(c)] = v }
                    i += 3
                }
                return
            }
            var firstChar: CGPDFInteger = 0
            var widths: CGPDFArrayRef?
            guard CGPDFDictionaryGetInteger(font, "FirstChar", &firstChar),
                  CGPDFDictionaryGetArray(font, "Widths", &widths), let widths else { return nil }
            var descriptor: CGPDFDictionaryRef?
            var missing: CGPDFReal = 0
            if CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor), let descriptor,
               CGPDFDictionaryGetNumber(descriptor, "MissingWidth", &missing), missing.isFinite {
                defaultWidth = missing
            }
            // Codes are bytes: a /FirstChar outside 0…255 leaves every code at the missing width.
            guard (0...255).contains(firstChar) else { return }
            for k in 0..<min(CGPDFArrayGetCount(widths), 256) {
                let code = firstChar + k
                guard (0...255).contains(code) else { continue }
                if let v = Self.number(widths, k) { table[UInt32(code)] = v }
            }
        }
    }

    // MARK: Fonts

    /// Maps the codes of one font to text (Lienzo's `PDFTextCollector.FontDecoder`, same rules in Kotlin).
    struct FontDecoder {
        var map: [UInt32: String] = [:]
        var codeBytes = 1
        /// No ToUnicode on a composite font: its codes are glyph ids.
        var undecodable = false
        var hasMap = false
        /// The last `parseCMap` stopped at its entry budget.
        var cut = false
        /// Simple fonts without ToUnicode: the base encoding and the `/Differences` overrides (code → text).
        var base: SimpleEncoding = .winAnsi
        var differences: [UInt8: String] = [:]
        /// Advance widths (nil when the font does not say them in a way read here).
        var widths: GlyphWidths?

        static let simple = FontDecoder()

        init() {}

        /// `cmapBytes` / `cmapEntries`: CMap bytes parsed and entries created so far in the document (updated).
        init(font: CGPDFDictionaryRef, cmapBytes: inout Int, cmapEntries: inout Int) {
            var subtype: UnsafePointer<CChar>?
            let subtypeName = CGPDFDictionaryGetName(font, "Subtype", &subtype) ? subtype.map { String(cString: $0) } : nil
            let isComposite = subtypeName == "Type0"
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
                } else if isComposite {
                    undecodable = true
                }
            } else if isComposite {
                // No ToUnicode, or one past the budget (read as if it were absent).
                undecodable = true
            }
            if !hasMap && !isComposite { readEncoding(font, subtype: subtypeName) }
            widths = GlyphWidths(font: font, subtype: subtypeName)
        }

        /// Advance of `bytes` in text space before horizontal scaling: Σ (w ÷ 1000 × size + Tc, + Tw for a one-byte
        /// code 32), with the codes as `widths` reads them. nil without widths.
        func advance(_ bytes: [UInt8], size: CGFloat, charSpacing: CGFloat, wordSpacing: CGFloat) -> CGFloat? {
            guard let widths else { return nil }
            var total: CGFloat = 0
            var i = 0
            let n = widths.codeBytes
            while i + n <= bytes.count {
                var code: UInt32 = 0
                for k in 0..<n { code = code << 8 | UInt32(bytes[i + k]) }
                total += widths.width(code) / 1000 * size + charSpacing
                if n == 1 && code == 32 { total += wordSpacing }
                i += n
            }
            return total
        }

        /// `/Encoding` of a simple font (`SimpleEncoding`): absent → the subtype's default; a name; or a dictionary
        /// (`/BaseEncoding` name, else the default; `/Differences` [code name name … code name …] with glyph names
        /// mapped by `glyphText`, at most 1024 array items).
        mutating func readEncoding(_ font: CGPDFDictionaryRef, subtype: String?) {
            var name: UnsafePointer<CChar>?
            var dict: CGPDFDictionaryRef?
            base = SimpleEncoding(defaultFor: subtype)
            if CGPDFDictionaryGetName(font, "Encoding", &name), let name {
                base = SimpleEncoding(name: String(cString: name))
            } else if CGPDFDictionaryGetDictionary(font, "Encoding", &dict), let dict {
                if CGPDFDictionaryGetName(dict, "BaseEncoding", &name), let name { base = SimpleEncoding(name: String(cString: name)) }
                var array: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(dict, "Differences", &array), let array else { return }
                var code = -1
                for i in 0..<min(CGPDFArrayGetCount(array), 1024) {
                    var n: CGPDFInteger = 0
                    var glyph: UnsafePointer<CChar>?
                    if CGPDFArrayGetInteger(array, i, &n) {
                        code = Int(n)
                    } else if CGPDFArrayGetName(array, i, &glyph), let glyph {
                        if (0...255).contains(code) { differences[UInt8(code)] = PDFTextExtractor.glyphText(String(cString: glyph)) }
                        if code >= 0 { code += 1 }
                    }
                }
            }
        }

        /// Parses a `ToUnicode` CMap; returns the entries it created (at most `maxEntries`: parsing stops at the first
        /// entry past it). Codes are 1 byte for a simple font whatever its `codespacerange` says; a composite font's
        /// codes have the width of its first `codespacerange` low bound, 2 bytes by default. Destinations are
        /// UTF-16BE (invalid sequences → U+FFFD).
        @discardableResult
        mutating func parseCMap(_ text: String, composite: Bool, maxEntries: Int = PDFBudget.maxCMapEntries) -> Int {
            codeBytes = composite ? 2 : 1
            hasMap = true
            var entries = 0
            var stopped = false
            defer { cut = stopped }
            func take(_ n: Int) -> Bool {
                guard n <= maxEntries - entries else { stopped = true; return false }
                entries += n
                return true
            }
            var tokens: [String] = []
            var i = text.startIndex
            while i < text.endIndex {
                let ch = text[i]
                if ch == "<" {
                    let end = text[i...].firstIndex(of: ">") ?? text.endIndex
                    tokens.append(String(text[i..<min(text.endIndex, end < text.endIndex ? text.index(after: end) : end)]))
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
            var sawCodespace = false
            parsing: while k < tokens.count {
                let t = tokens[k]
                switch t {
                case "begincodespacerange", "beginbfchar", "beginbfrange": section = t; k += 1; continue
                case "endcodespacerange", "endbfchar", "endbfrange": section = ""; k += 1; continue
                default: break
                }
                switch section {
                case "begincodespacerange":
                    if composite, !sawCodespace, let lo = hex(t), !lo.isEmpty { codeBytes = min(4, lo.count); sawCodespace = true }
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
                if differences.isEmpty && base == .winAnsi { return PDFTextExtractor.cp1252(bytes) }
                var out = ""
                for b in bytes { out += differences[b] ?? base.text(b) }
                return out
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
