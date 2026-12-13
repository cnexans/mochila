import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// The full-text indexer (docs/SPEC.md «Import pipeline» step 7, D2, D9): books FIFO by `added_at`, claimed so two
/// processes never index the same book, written to `page_text` 25 units per transaction, resumable.
public final class Indexer {
    public static let batchSize = 25
    public static let staleAfterMs: Int64 = 60_000
    public static let heartbeatEveryMs: Int64 = 10_000
    /// «Sin texto»: at least this share of the units have fewer than `minLetters` letters.
    public static let noTextShare = 0.9
    public static let minLetters = 20

    public let library: Library
    public let owner: String
    private let recognizeScans: Bool

    /// `owner` identifies this process (`app:<launch id>`, `cli:<pid>:<start>`).
    public init(library: Library, owner: String, recognizeScans: Bool = false) {
        self.recognizeScans = recognizeScans
        self.library = library
        self.owner = owner
    }

    public static func cliOwner() -> String {
        "cli:\(ProcessInfo.processInfo.processIdentifier):\(Int64(Date().timeIntervalSince1970 * 1000))"
    }

    /// Claims of dead owners (heartbeat older than 60 s) go back to `pending`. Returns how many.
    @discardableResult
    public func releaseStaleClaims() throws -> Int {
        try library.write {
            let limit = library.now() - Self.staleAfterMs
            let n = try library.db.scalarInt("SELECT COUNT(*) FROM books WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)", [limit]) ?? 0
            try library.db.run("""
                UPDATE books SET text_state = 'pending', text_owner = NULL, text_heartbeat = NULL
                WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)
                """, [limit])
            return n
        }
    }

    /// Claims `bookId` (D9). False when another live owner has it or it is not pending.
    public func claim(_ bookId: String) throws -> Bool {
        try library.write {
            let now = library.now()
            try library.db.run("""
                UPDATE books SET text_state = 'indexing', text_owner = ?, text_heartbeat = ?
                WHERE id = ? AND deleted_at IS NULL AND (text_state = 'pending' OR (text_state = 'indexing' AND text_heartbeat < ?))
                """, [owner, now, bookId, now - Self.staleAfterMs])
            return try library.db.queryOne("SELECT text_owner FROM books WHERE id = ? AND text_state = 'indexing'", [bookId])?.string("text_owner") == owner
        }
    }

    /// The next pending book (FIFO by `added_at`, then id), claimed; nil when none.
    public func claimNext() throws -> String? {
        while true {
            guard let id = try library.read({
                try library.db.queryOne("""
                    SELECT id FROM books WHERE text_state = 'pending' AND deleted_at IS NULL ORDER BY added_at, id LIMIT 1
                    """)?.string("id")
            }) else { return nil }
            if try claim(id) { return id }
        }
    }

    /// Puts a failed (or finished) book back in the queue («Reintentar»): its rows are removed.
    public func requeue(_ bookId: String) throws {
        try library.write {
            try library.db.run("DELETE FROM page_text WHERE book_id = ?", [bookId])
            try library.db.run("""
                UPDATE books SET text_state = 'pending', text_units_done = 0, text_error = NULL, text_owner = NULL, text_heartbeat = NULL
                WHERE id = ?
                """, [bookId])
        }
    }

    /// Indexes every pending book. `progress(bookId, done, total)` after each batch. Returns the ids indexed.
    @discardableResult
    public func runAll(progress: (String, Int, Int) -> Void = { _, _, _ in }, isCancelled: @escaping () -> Bool = { false }) throws -> [String] {
        try releaseStaleClaims()
        var done: [String] = []
        while !isCancelled(), let id = try claimNext() {
            try index(id, progress: { progress(id, $0, $1) }, isCancelled: isCancelled)
            done.append(id)
        }
        return done
    }

    /// Indexes one claimed book to the end (or until cancelled: the claim is released and the book stays resumable).
    public func index(_ bookId: String, progress: (Int, Int) -> Void = { _, _ in }, isCancelled: @escaping () -> Bool = { false }) throws {
        let book = try library.requireBook(bookId)
        do {
            switch book.format {
            case .pdf: try indexPDF(book, progress: progress, isCancelled: isCancelled)
            case .epub: try indexEPUB(book, progress: progress, isCancelled: isCancelled)
            }
            if isCancelled() { try release(bookId); return }
            try finish(bookId)
        } catch let e as LibretaError where e.isCancellation {
            try release(bookId)
        } catch let e as OwnershipLost {
            _ = e
        } catch {
            let message = (error as? LibretaError)?.message ?? SystemErrorText.spanish(error)
            try library.write {
                try library.db.run("""
                    UPDATE books SET text_state = 'failed', text_error = ?, text_owner = NULL, text_heartbeat = NULL
                    WHERE id = ? AND text_owner = ?
                    """, [message, bookId, owner])
            }
        }
    }

    struct OwnershipLost: Error {}

    func release(_ bookId: String) throws {
        try library.write {
            try library.db.run("UPDATE books SET text_state = 'pending', text_owner = NULL, text_heartbeat = NULL WHERE id = ? AND text_owner = ?",
                               [bookId, owner])
        }
    }

    /// Writes one batch of units and the progress counter, checking the claim first.
    func commit(_ bookId: String, units: [(Int, String)], doneUnits: Int) throws {
        try library.write {
            guard try library.db.queryOne("SELECT text_owner FROM books WHERE id = ? AND text_state = 'indexing'", [bookId])?.string("text_owner") == owner else {
                throw OwnershipLost()
            }
            for (unit, text) in units where !text.isEmpty {
                try library.db.run("INSERT OR REPLACE INTO page_text (book_id, unit, text) VALUES (?, ?, ?)", [bookId, unit, text])
            }
            try library.db.run("UPDATE books SET text_units_done = ?, text_heartbeat = ? WHERE id = ?", [doneUnits, library.now(), bookId])
        }
    }

    func indexPDF(_ book: Book, progress: (Int, Int) -> Void, isCancelled: @escaping () -> Bool) throws {
        let url = library.location.bookURL(fileName: book.fileName)
        let doc = try PDFImporter.open(url: url, limits: Importer.pdfLimits)
        let session = PDFTextExtractor.session(document: doc, limits: .lecturas)
        let total = doc.numberOfPages
        var unit = book.textUnitsDone
        while unit < total {
            if isCancelled() { session.cancel(); throw LibretaErrorFactory.cancelled }
            var batch: [(Int, String)] = []
            let end = min(total, unit + Self.batchSize)
            for i in unit..<end {
                if isCancelled() { session.cancel(); throw LibretaErrorFactory.cancelled }
                let native = session.text(i)
                let text = recognizeScans ? OfflineOCR.text(native, document: doc, index: i) : native
                batch.append((i + 1, recognizeScans ? OfflineOrganization.repair(text) : text))
            }
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            try commit(book.id, units: batch, doneUnits: end)
            unit = end
            progress(unit, total)
        }
    }

    func indexEPUB(_ book: Book, progress: (Int, Int) -> Void, isCancelled: @escaping () -> Bool) throws {
        let pkg = try EPUBPackage(url: library.location.bookURL(fileName: book.fileName))
        let spine = pkg.linearSpine
        let total = spine.count
        var unit = book.textUnitsDone
        while unit < total {
            if isCancelled() { throw LibretaErrorFactory.cancelled }
            var batch: [(Int, String)] = []
            let end = min(total, unit + Self.batchSize)
            for i in unit..<end {
                let text = (try? pkg.data(path: spine[i].path)).flatMap { $0 }.map { EPUBText.blocks(of: $0).joined(separator: "\n") } ?? ""
                batch.append((i, text))
            }
            try commit(book.id, units: batch, doneUnits: end)
            unit = end
            progress(unit, total)
        }
    }

    /// `done`, or `none` when ≥ 90 % of the units have fewer than 20 letters (rows kept).
    func finish(_ bookId: String) throws {
        try library.write {
            let units = try library.db.scalarInt("SELECT text_units_done FROM books WHERE id = ?", [bookId]) ?? 0
            var withText = 0
            for r in try library.db.query("SELECT text FROM page_text WHERE book_id = ?", [bookId]) {
                if EPUBText.letters(r.string("text") ?? "") >= Self.minLetters { withText += 1 }
            }
            let state = units == 0 || Double(units - withText) >= Self.noTextShare * Double(units) ? "none" : "done"
            try library.db.run("""
                UPDATE books SET text_state = ?, text_error = NULL, text_owner = NULL, text_heartbeat = NULL WHERE id = ? AND text_owner = ?
                """, [state, bookId, owner])
        }
    }
}
