import Foundation
import LienzoCore

/// Link previews (docs/SPEC.md "Link previews", CA19): a pasted, dropped, added or shared URL becomes a
/// card AT ONCE (placeholder: URL, site = host; YouTube → video card with the standard thumbnail); its
/// preview (title, image, site icon, PDF first page) is resolved off the main thread by LienzoCore's
/// `LinkPreviewer` and written into the SAME batch as the card (`LienzoStore.fillLinkPreviews` with
/// `continuing:`), so one ⌘Z removes card and preview together. Images are stored in the asset store
/// (`imageAssetId` / `iconAssetId`), so previews show offline and travel in `.lienzo` files.
extension AppModel {
    /// Fills the previews of just-created link / video cards (other kinds are ignored), continuing the
    /// batch that created them. The cards show a loading state until the preview is written.
    /// `unreachableOrigins`: origins this gesture already found unreachable (an image URL whose host did not
    /// answer): the previews do not ask them again, so such a card gets its title from the URL at once instead
    /// of after another `LinkPreviewer.timeout`.
    func startLinkPreviews(for items: [Item], continuing batchId: String?, unreachableOrigins: Set<String> = []) {
        let ids = items.filter { $0.kind == .link || $0.kind == .video }.map(\.id)
        startLinkPreviews(ids: ids, continuing: batchId, unreachableOrigins: unreachableOrigins)
    }

    /// See `startLinkPreviews(for:continuing:)`. Cards already loading are skipped. Without a batch the
    /// preview gets its own batch, recorded in the undo history.
    func startLinkPreviews(ids: [String], continuing batchId: String?, unreachableOrigins: Set<String> = []) {
        let ids = ids.filter { !canvas.loadingPreviews.contains($0) }
        guard !ids.isEmpty, linkPreviewer.isEnabled else { return }
        let batch = batchId ?? IDGenerator.make()
        library.adoptOwnBatch(batch)
        canvas.loadingPreviews.formUnion(ids)
        let libraryPath = library.libraryPath
        previewQueue.add(ids, batchId: batch, library: libraryPath)
        let store = store, previewer = linkPreviewer.treatingAsUnreachable(unreachableOrigins)
        Task { [weak self] in
            let result: Result<[LinkPreviewOutcome], Error>
            do {
                result = .success(try await store.fillLinkPreviews(itemIds: ids, actor: Actor.user, continuing: batch,
                                                                   intent: "Vista previa del enlace", using: previewer))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            // The queue entry goes once the write is done (or nothing was left to write); a failed write
            // (busy library) is retried by `resumePendingLinkPreviews`.
            if case .success = result { self.previewQueue.remove(ids, library: libraryPath) }
            self.finishLinkPreviews(ids: ids, result: result, undoTitle: batchId == nil ? "Vista previa del enlace" : nil)
        }
    }

    /// "Actualizar vista previa" (card menu): fetches the previews of the card (or of the selected link and
    /// video cards when the card is selected) again and replaces them, as ONE new batch in the undo history.
    /// Offline, or when the page cannot be read, nothing is lost (the core only fills empty fields then).
    func refreshLinkPreview(_ id: String) {
        let ids = targetIds(for: id).filter { document.item($0).map { $0.kind == .link || $0.kind == .video } ?? false }
            .filter { !canvas.loadingPreviews.contains($0) }
        guard !ids.isEmpty else { return }
        guard linkPreviewer.isEnabled else {
            show("Sin conexión: no se puede actualizar la vista previa", style: .error)
            return
        }
        let title = "Actualizar vista previa"
        let batch = IDGenerator.make()
        library.adoptOwnBatch(batch)
        canvas.loadingPreviews.formUnion(ids)
        let store = store, previewer = linkPreviewer
        Task { [weak self] in
            let result: Result<[LinkPreviewOutcome], Error>
            do {
                result = .success(try await store.fillLinkPreviews(itemIds: ids, actor: Actor.user, continuing: batch,
                                                                   intent: title, mode: .refresh, using: previewer))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.finishLinkPreviews(ids: ids, result: result, undoTitle: title)
            guard case .success(let outcomes) = result, let message = Self.refreshMessage(outcomes) else { return }
            self.show(message.text, style: message.style)
        }
    }

    /// What "Actualizar vista previa" tells the user once the previews are back (nil: nothing to say, the
    /// cards changed as asked):
    /// - a page that could not be read (nothing written): "No se pudo obtener la vista previa del enlace";
    /// - a page that still declares an image which could not be downloaded (the core keeps the stored one):
    ///   "No se pudo descargar la imagen; se mantiene la anterior" (or "…de la vista previa" when there was
    ///   none), also when the title or summary did change;
    /// - nothing new: "La vista previa ya está al día".
    nonisolated static func refreshMessage(_ outcomes: [LinkPreviewOutcome]) -> (text: String, style: StatusMessage.Style)? {
        refreshMessage(outcomes.map(RefreshResult.init))
    }

    /// What one card's refresh gave, as `refreshMessage` reads it.
    struct RefreshResult: Equatable, Sendable {
        /// Something was written.
        var changed: Bool
        /// The page could not be read (only a preview derived from the URL).
        var unread: Bool
        /// The page declares an image that could not be downloaded.
        var imageFailed: Bool
        /// The card (after the write) still has a stored image.
        var hasStoredImage: Bool

        init(changed: Bool, unread: Bool, imageFailed: Bool, hasStoredImage: Bool) {
            self.changed = changed; self.unread = unread; self.imageFailed = imageFailed; self.hasStoredImage = hasStoredImage
        }

        init(_ outcome: LinkPreviewOutcome) {
            let p = outcome.preview
            self.init(changed: outcome.changed, unread: p.map { !$0.didFetch } ?? false,
                      imageFailed: p.map { $0.didFetch && $0.image == nil && $0.declaredImageURL != nil } ?? false,
                      hasStoredImage: outcome.item?.content.imageAssetId != nil)
        }
    }

    nonisolated static func refreshMessage(_ results: [RefreshResult]) -> (text: String, style: StatusMessage.Style)? {
        let changed = results.contains(where: \.changed)
        if !changed, results.contains(where: \.unread) {
            return ("No se pudo obtener la vista previa del enlace", .error)
        }
        if let failed = results.first(where: \.imageFailed) {
            return (failed.hasStoredImage ? "No se pudo descargar la imagen; se mantiene la anterior"
                                          : "No se pudo descargar la imagen de la vista previa", .error)
        }
        return changed ? nil : ("La vista previa ya está al día", .info)
    }

    /// Completes previews recorded in `previewQueue` for this library (the app quit, or the iPad's Share
    /// Extension closed before they arrived), each in the batch that created its card. Cards that are
    /// gone or already have a preview are dropped from the queue.
    func resumePendingLinkPreviews() {
        let libraryPath = library.libraryPath
        let entries = previewQueue.entries(library: libraryPath)
        guard !entries.isEmpty, linkPreviewer.isEnabled else { return }
        var done: [String] = []
        var byBatch: [String?: [String]] = [:]
        var order: [String?] = []
        for entry in entries where !canvas.loadingPreviews.contains(entry.itemId) {
            guard let item = try? store.item(entry.itemId), item.kind == .link || item.kind == .video, !Self.hasPreview(item) else {
                done.append(entry.itemId)
                continue
            }
            if byBatch[entry.batchId] == nil { order.append(entry.batchId) }
            byBatch[entry.batchId, default: []].append(entry.itemId)
        }
        previewQueue.remove(done, library: libraryPath)
        for batch in order {
            startLinkPreviews(ids: byBatch[batch] ?? [], continuing: batch)
        }
    }

    /// True when a card already shows a complete preview (title plus a stored image or site icon).
    nonisolated static func hasPreview(_ item: Item) -> Bool {
        let c = item.content
        guard let title = c.title, !title.isEmpty else { return false }
        return c.imageAssetId != nil || c.iconAssetId != nil
    }

    /// Back on the main actor after a preview write: the cards stop loading, the board and panels reload.
    private func finishLinkPreviews(ids: [String], result: Result<[LinkPreviewOutcome], Error>, undoTitle: String?) {
        canvas.loadingPreviews.subtract(ids)
        switch result {
        case .failure(let error):
            report(error)
        case .success(let outcomes):
            guard let written = outcomes.first(where: \.changed) else { return }
            library.noteOwnWrite(batchId: written.batch?.id, undoTitle: undoTitle)
            if let current = navigation.currentBoardId, outcomes.contains(where: { $0.item?.boardId == current }) {
                reloadCurrentBoard()
            }
        }
    }
}
