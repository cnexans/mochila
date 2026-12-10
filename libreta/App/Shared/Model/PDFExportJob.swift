import CoreGraphics
import Foundation
import LibretaCore
import Observation

/// PDF export for the apps (docs/SPEC.md "PDF · Export"; docs/APP_NOTES.md "Exports"): the same pages as
/// `PDFExporter.export` (vector strokes, selectable text, vector math, embedded PDF backgrounds), but written page by
/// page straight into the destination file — a large notebook is never whole in memory — off the main thread, with
/// progress and cancellation. The file appears complete or not at all (a cancelled or failed export leaves nothing,
/// and an existing file is kept).
enum PDFStreamExporter {
    /// Writes the live pages of `notebookId` (`pageIds` nil = all, else those pages in notebook order) to `url`.
    /// `progress(done, total)` runs after each page (on the calling thread); `isCancelled` is polled between pages
    /// and a cancelled export throws `CancellationError`.
    nonisolated static func write(store: LibretaStore, notebookId: String, pageIds: [String]?, to url: URL,
                                  progress: (Int, Int) -> Void = { _, _ in },
                                  isCancelled: () -> Bool = { false }) throws {
        let notebook = try store.requireNotebook(notebookId)
        var pages = try store.pages(notebookId: notebookId)
        if let ids = pageIds {
            let live = Set(pages.map(\.id))
            for id in ids where !live.contains(id) { throw LibretaError(.notFound, "No se encontró la página: \(id)") }
            let wanted = Set(ids)
            pages = pages.filter { wanted.contains($0.id) }
        }
        guard !pages.isEmpty else { throw LibretaError(.invalid, "No hay páginas para exportar") }
        // Written next to the destination and moved into place when complete: the file never exists half-written
        // and an existing file is only replaced by a finished export.
        let partial = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).partial")
        guard let consumer = CGDataConsumer(url: partial as CFURL) else { throw LibretaError(.io, "No se puede crear el PDF") }
        let info: [CFString: Any] = [kCGPDFContextCreator: "Libreta \(LibretaVersion.current)", kCGPDFContextTitle: notebook.title]
        var first = CGRect(x: 0, y: 0, width: pages[0].paper.width, height: pages[0].paper.height)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &first, info as CFDictionary) else {
            throw LibretaError(.io, "No se puede crear el PDF")
        }
        var closed = false
        func discard() {
            if !closed { ctx.closePDF(); closed = true }
            try? FileManager.default.removeItem(at: partial)
        }
        let assets = StoreDisplayListAssets(store: store)
        let renderer = CGDisplayListRenderer(assets: assets, textDrawer: CoreTextBoxDrawer())
        renderer.grainResolution = 4
        progress(0, pages.count)
        for (n, page) in pages.enumerated() {
            if isCancelled() { discard(); throw CancellationError() }
            let list: DisplayList
            do { list = try PageRenderer.displayList(store: store, pageId: page.id) } catch { discard(); throw error }
            var box = CGRect(x: 0, y: 0, width: list.size.width, height: list.size.height)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: box.height)
            ctx.scaleBy(x: 1, y: -1)
            autoreleasepool { renderer.draw(renderable(list, assets: assets), in: ctx) }
            ctx.restoreGState()
            ctx.endPDFPage()
            progress(n + 1, pages.count)
        }
        ctx.closePDF()
        closed = true
        if isCancelled() { discard(); throw CancellationError() }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: url)
            }
        } catch {
            discard()
            throw error
        }
    }

    /// The list without PDF backgrounds over `PDFBudget` (a hostile page is left blank rather than hanging the export;
    /// same rule as the core's exporter).
    nonisolated static func renderable(_ list: DisplayList, assets: StoreDisplayListAssets) -> DisplayList {
        guard let bg = list.layers[.background], !bg.isEmpty else { return list }
        var out = list
        out.layers[.background] = bg.filter { item in
            guard case .pdfPage(let assetId, let index, _) = item else { return true }
            guard let page = assets.pdfPage(assetId: assetId, index: index) else { return false }
            return PDFBudget.canRender(page)
        }
        return out
    }
}

/// Thread-safe cancel flag polled by the export between pages.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// A running export: what the progress banner shows («Exportando PDF… 3 de 40 páginas» + «Cancelar»).
@MainActor
@Observable
final class ExportActivity {
    let label: String
    private(set) var done = 0
    private(set) var total = 0
    private(set) var cancelled = false
    @ObservationIgnored let flag = CancelFlag()

    init(label: String) { self.label = label }

    var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    var detail: String { total > 0 ? "\(min(done, total)) de \(total) \(total == 1 ? "página" : "páginas")" : "Preparando…" }

    func cancel() {
        cancelled = true
        flag.set()
    }

    func report(_ done: Int, _ total: Int) {
        self.done = done
        self.total = total
    }
}

extension AppModel {
    /// Writes the PDF of a notebook (or some of its pages) to `url` off the main thread while `exportActivity`
    /// shows its progress. Throws `CancellationError` when «Cancelar» was pressed (no file is left), or when another
    /// export is already running.
    func exportPDF(notebookId: String, pageIds: [String]? = nil, to url: URL) async throws {
        guard let store else { throw LibretaError(.io, "La biblioteca no está abierta") }
        guard exportActivity == nil else { throw LibretaError(.invalid, "Ya hay una exportación en curso") }
        let activity = ExportActivity(label: "Exportando PDF…")
        exportActivity = activity
        defer { if exportActivity === activity { exportActivity = nil } }
        let flag = activity.flag
        try await Task.detached(priority: .userInitiated) {
            try PDFStreamExporter.write(store: store, notebookId: notebookId, pageIds: pageIds, to: url,
                                        progress: { done, total in
                                            DispatchQueue.main.async { MainActor.assumeIsolated { activity.report(done, total) } }
                                        },
                                        isCancelled: { flag.isSet })
        }.value
    }

    /// Writes the PDF into a fresh temporary folder (iPad: the file then goes to the share sheet / Files, which
    /// removes the folder when done). The folder is removed on failure or cancellation.
    func exportPDFToTemporaryFile(notebookId: String, pageIds: [String]? = nil, name: String) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        do {
            try await exportPDF(notebookId: notebookId, pageIds: pageIds, to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }
}
