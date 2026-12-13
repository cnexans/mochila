import Foundation
import CoreGraphics

// A1 and A2 of «Core additions for Lecturas» (docs/SPEC.md): extraction limits as parameters and a per-page
// extraction session. Libreta's own import keeps calling `PDFTextExtractor.pageTexts` with its defaults.

/// Limits of a text extraction run (A1). `libreta` are the constants Libreta has always used; `lecturas` are the
/// limits of Lecturas' indexer (docs/SPEC.md of Lecturas, «Security»: 2 s per page, 10 min per document, 64 Ki
/// characters per page, 32 Mi per document).
public struct ExtractionLimits: Hashable, Sendable {
    /// Deadline of one page in a session (`PDFExtractionSession.text`). `pageTexts` ignores it.
    public var perPageSeconds: TimeInterval
    /// Deadline of a whole `pageTexts` run. A session never enforces it: the caller sums its pages' times.
    public var perDocumentSeconds: TimeInterval
    /// Unicode scalars kept per page (the text is cut there).
    public var perPageCharacters: Int
    /// Unicode scalars of a whole `pageTexts` run (later pages give ""). A session never enforces it.
    public var perDocumentCharacters: Int

    public init(perPageSeconds: TimeInterval, perDocumentSeconds: TimeInterval, perPageCharacters: Int,
                perDocumentCharacters: Int) {
        self.perPageSeconds = perPageSeconds
        self.perDocumentSeconds = perDocumentSeconds
        self.perPageCharacters = perPageCharacters
        self.perDocumentCharacters = perDocumentCharacters
    }

    public static let libreta = ExtractionLimits(perPageSeconds: PDFTextExtractor.deadline,
                                                 perDocumentSeconds: PDFTextExtractor.deadline,
                                                 perPageCharacters: PDFTextExtractor.maxPageCharacters,
                                                 perDocumentCharacters: PDFTextExtractor.maxDocumentCharacters)
    public static let lecturas = ExtractionLimits(perPageSeconds: 2, perDocumentSeconds: 600,
                                                  perPageCharacters: 65_536, perDocumentCharacters: 32 << 20)
}

/// A cancellation flag shared between threads.
final class PDFCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Text of one page at a time (A2), for indexers that work page by page, resume after a relaunch and extract single
/// pages on demand.
///
/// State is per page: decoders are cached by font object, but every font's CMap has its own byte and entry budget
/// (`PDFBudget.maxCMapTotalBytes` / `maxCMapEntries`), and the character cap and the deadline
/// (`limits.perPageSeconds`) apply to the page alone. So `text(i)` depends only on the file and `i`, whatever pages
/// were extracted before and in which order; for PDFs within the budgets it equals `pageTexts(document:)[i]`.
/// The document budget (`perDocumentSeconds`, `perDocumentCharacters`) is the caller's to enforce.
///
/// Not thread-safe except `cancel()`, which may be called from any thread: the page being read stops at its next
/// operator and returns what it has; later calls return "".
public final class PDFExtractionSession {
    public let document: CGPDFDocument
    public let limits: ExtractionLimits
    private let flag = PDFCancelFlag()
    private let state: PDFTextExtractor.DocumentState
    /// True when the last `text(_:)` call stopped at its per-page deadline (its text is what was read until then).
    public private(set) var lastPageTimedOut = false

    init(document: CGPDFDocument, limits: ExtractionLimits) {
        self.document = document
        self.limits = limits
        state = PDFTextExtractor.DocumentState(deadline: .distantFuture, cancelFlag: flag)
        state.pageCharacterCap = limits.perPageCharacters
        state.perFontBudgets = true
    }

    public var pageCount: Int { document.numberOfPages }

    /// Text of page `pageIndex` (0-based): lines joined by `\n`, as `pageTexts`. "" out of range, for pages over
    /// `PDFBudget.maxContentBytes`, and once cancelled.
    public func text(_ pageIndex: Int) -> String {
        lastPageTimedOut = false
        guard !flag.isSet, pageIndex >= 0, pageIndex < pageCount, let page = document.page(at: pageIndex + 1) else { return "" }
        state.deadline = Date().addingTimeInterval(limits.perPageSeconds)
        state.expired = false
        state.characters = 0
        let text = autoreleasepool { PDFTextExtractor.pageText(page, state: state) }
        if state.expired && !flag.isSet { lastPageTimedOut = true }
        return text
    }

    /// Text of page `pageIndex` with the quad of every UTF-16 unit (A3). `positioned(i).text == text(i)` (same scan,
    /// same limits); `.empty` where `text` gives "".
    public func positioned(_ pageIndex: Int) -> PositionedPageText {
        lastPageTimedOut = false
        guard !flag.isSet, pageIndex >= 0, pageIndex < pageCount, let page = document.page(at: pageIndex + 1) else { return .empty }
        state.deadline = Date().addingTimeInterval(limits.perPageSeconds)
        state.expired = false
        state.characters = 0
        let result = autoreleasepool { PDFTextExtractor.positionedPageText(page, state: state) }
        if state.expired && !flag.isSet { lastPageTimedOut = true }
        return result
    }

    /// Stops the page being read (from any thread) and every later call.
    public func cancel() { flag.set() }

    public var isCancelled: Bool { flag.isSet }
}

extension PDFTextExtractor {
    /// A per-page extraction session over an open document (A2).
    public static func session(document: CGPDFDocument, limits: ExtractionLimits = .libreta) -> PDFExtractionSession {
        PDFExtractionSession(document: document, limits: limits)
    }
}
