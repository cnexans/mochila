import Foundation

/// Assets stored for a link preview (`LienzoStore.importPreviewAssets`).
public struct LinkPreviewAssets: Hashable, Sendable {
    public var image: Asset?
    public var icon: Asset?
    public init(image: Asset? = nil, icon: Asset? = nil) { self.image = image; self.icon = icon }
}

/// How `Writer.applyLinkPreview` treats what the card already has.
public enum LinkPreviewMode: String, Codable, Hashable, Sendable {
    /// Completing a card just created: only empty fields are set (plus the placeholders `addItem` put there:
    /// `siteName` = host, a video's `hqdefault` thumbnail). A title the user or agent gave is kept.
    case fill
    /// "Actualizar vista previa" / `lienzo refresh`: every preview field is replaced by the fresh value (a field
    /// the page no longer has is cleared; the title only when there is a new one and the card's title was not typed:
    /// `ItemContent.titleEdited`). A preview that could not be
    /// fetched (`.derived`) only fills empty fields, so a refresh while offline never loses data. When the page
    /// still declares an image but it could not be downloaded (`declaredImageURL` set, `image` nil), the stored
    /// image, its URL and the icon are kept.
    case refresh
}

/// Result of `LienzoStore.fillLinkPreview`.
public struct LinkPreviewOutcome: Sendable {
    /// The card after the write (nil when it is gone).
    public var item: Item?
    /// The resolved preview (nil when previews are disabled or the URL is not http(s)).
    public var preview: LinkPreview?
    /// Batch the changes went into (nil when nothing changed).
    public var batch: Batch?
    public var changeCount: Int
    /// Why nothing was written, when it was not: `disabled`, `not_a_link`, `deleted`, `url_changed`,
    /// `batch_undone`, `unchanged`. (`deleted` with `changeCount > 0`: the card was deleted while its preview loaded and
    /// the preview went into the deleted card, for an undo of the delete.)
    ///
    /// When the batch being continued was undone but the card is alive again (redo = undo of that undo), the
    /// preview is written into the batch that brought the card back instead (`batch` says which), so the card
    /// is not left as a placeholder and the next undo removes card and preview together.
    public var skipped: String?

    public var changed: Bool { changeCount > 0 }
}

extension LienzoStore {
    /// Stores the preview's image and icon in the asset store (deduplicated by sha256). Call it outside a
    /// `write` (it writes files). Bytes that cannot be stored are dropped.
    public func importPreviewAssets(_ preview: LinkPreview) -> LinkPreviewAssets {
        func store(_ i: PreviewImage?) -> Asset? {
            guard let i else { return nil }
            return try? importAsset(data: i.data, originalName: i.originalName, mime: i.mime, requireImage: true)
        }
        return LinkPreviewAssets(image: store(preview.image), icon: store(preview.icon))
    }

    /// Resolves the preview of a link/video card and writes it, as ONE call apps and the CLI share:
    ///
    /// ```swift
    /// // 1. The gesture: the card appears at once (one batch = one undo step).
    /// let r = try store.write(actor: Actor.user, intent: "Pegar enlace") { try $0.addLink(to: board, url: url) }
    /// // 2. Later, off the main thread: the preview lands in the SAME batch, so ⌘Z removes card + preview.
    /// let outcome = try await store.fillLinkPreview(itemId: r.value.id, actor: Actor.user,
    ///                                               continuing: r.batch?.id, using: LinkPreviewer())
    /// ```
    ///
    /// - `continuing`: batch of the card's creation (nil = a new batch with `intent`). If that batch was undone
    ///   meanwhile, nothing is written (`skipped: "batch_undone"`), unless the card was brought back since (redo):
    ///   the preview then joins the batch that revived it (`revivalBatch`), so undoing that batch removes card and
    ///   preview together.
    /// - The card is re-read before writing: with another URL (`url_changed`) → skipped. Deleted (`deleted`): skipped,
    ///   except in mode `fill` continuing a batch (the card was deleted while its preview loaded): the preview is then
    ///   written into the deleted card, inside that batch, so undoing the delete brings the card back complete instead
    ///   of as a placeholder (`outcome.item` stays nil, `skipped` is `deleted`, `changeCount` counts the write).
    /// - Network failures never throw (the preview falls back to a derived title); database errors do.
    public func fillLinkPreview(itemId: String, actor: String, continuing batchId: String? = nil, intent: String? = nil,
                                mode: LinkPreviewMode = .fill, using previewer: LinkPreviewer) async throws -> LinkPreviewOutcome {
        let intoDeleted = batchId != nil && mode == .fill
        let (target, skip) = try previewTarget(itemId, intoDeleted: intoDeleted)
        guard let item = target else { return skip! }
        guard let preview = await previewer.preview(item.content.url ?? "") else {
            return LinkPreviewOutcome(item: item.deleted ? nil : item, preview: nil, batch: nil, changeCount: 0, skipped: "disabled")
        }
        return try writeLinkPreview(itemId: itemId, preview: preview, actor: actor, continuing: batchId, intent: intent, mode: mode)
    }

    /// The card a preview is resolved for, or (nil and) the outcome that skips it (`deleted`, `not_a_link`).
    private func previewTarget(_ itemId: String, intoDeleted: Bool) throws -> (Item?, LinkPreviewOutcome?) {
        func skip(_ item: Item?, _ reason: String) -> (Item?, LinkPreviewOutcome?) {
            (nil, LinkPreviewOutcome(item: item, preview: nil, batch: nil, changeCount: 0, skipped: reason))
        }
        guard let item = try self.item(itemId, includeDeleted: true), !item.deleted || intoDeleted else { return skip(nil, "deleted") }
        guard item.kind == .link || item.kind == .video, item.content.url != nil else {
            return item.deleted ? skip(nil, "deleted") : skip(item, "not_a_link")
        }
        return (item, nil)
    }

    /// Previews of several cards, resolved concurrently (at most `maxConcurrent` at a time, default 4). Each one is
    /// written as soon as it resolves (`continuing` as in `fillLinkPreview`; without it, the first write's new batch is
    /// continued by the others, so the whole call is still one undo step): a slow host never keeps the other cards of a
    /// paste waiting. Returns one outcome per id, in order (`changeCount` and `batch` are those of that card's write).
    /// `onWrite(index, outcome)` is called right after each card's write (on the calling task), so an app whose own
    /// batches do not trigger live reload can show each card as it fills.
    public func fillLinkPreviews(itemIds: [String], actor: String, continuing batchId: String? = nil, intent: String? = nil,
                                 mode: LinkPreviewMode = .fill, using previewer: LinkPreviewer,
                                 maxConcurrent: Int = 4,
                                 onWrite: ((_ index: Int, _ outcome: LinkPreviewOutcome) -> Void)? = nil) async throws -> [LinkPreviewOutcome] {
        let intoDeleted = batchId != nil && mode == .fill
        var outcomes = itemIds.map { _ in LinkPreviewOutcome(item: nil, preview: nil, batch: nil, changeCount: 0, skipped: nil) }
        var pending: [(index: Int, url: String)] = []
        var targets: [Int: Item] = [:]
        for (i, id) in itemIds.enumerated() {
            let (target, skip) = try previewTarget(id, intoDeleted: intoDeleted)
            if let item = target { pending.append((i, item.content.url ?? "")); targets[i] = item } else { outcomes[i] = skip! }
        }
        var batch = batchId
        var failure: Error?
        var next = 0
        await withTaskGroup(of: (Int, LinkPreview?).self) { group in
            func launch() {
                guard next < pending.count else { return }
                let (i, u) = pending[next]
                next += 1
                group.addTask { (i, await previewer.preview(u)) }
            }
            for _ in 0..<max(1, maxConcurrent) { launch() }
            for await (i, p) in group {
                guard failure == nil else { continue }
                do {
                    if let p {
                        let outcome = try writeLinkPreview(itemId: itemIds[i], preview: p, actor: actor, continuing: batch,
                                                           intent: intent, mode: mode)
                        if batchId == nil, batch == nil, let created = outcome.batch?.id { batch = created }
                        outcomes[i] = outcome
                        onWrite?(i, outcome)
                    } else {
                        let current = try item(itemIds[i])
                        outcomes[i] = LinkPreviewOutcome(item: current, preview: nil, batch: nil, changeCount: 0,
                                                         skipped: current == nil && targets[i]?.deleted == true ? "deleted" : "disabled")
                    }
                } catch {
                    failure = error
                    group.cancelAll()
                    continue
                }
                launch()
            }
        }
        if let failure { throw failure }
        return outcomes
    }

    /// Writes an already resolved preview (stores its assets first). See `fillLinkPreview`.
    public func writeLinkPreview(itemId: String, preview: LinkPreview, actor: String, continuing batchId: String? = nil,
                                 intent: String? = nil, mode: LinkPreviewMode = .fill) throws -> LinkPreviewOutcome {
        let assets = importPreviewAssets(preview)
        let intoDeleted = batchId != nil && mode == .fill
        do {
            let r = try write(actor: actor, intent: intent, continuing: batchId) { w in
                try w.applyLinkPreviewChecked(itemId, preview, assets: assets, mode: mode, intoDeleted: intoDeleted)
            }
            return LinkPreviewOutcome(item: r.value.0, preview: preview, batch: r.batch, changeCount: r.changeCount,
                                      skipped: r.value.1 ?? (r.changeCount == 0 ? "unchanged" : nil))
        } catch let e as LienzoError where e.code == .conflict && batchId != nil {
            guard let revived = try revivalBatch(itemId: itemId, undone: batchId!) else {
                return LinkPreviewOutcome(item: try item(itemId), preview: preview, batch: nil, changeCount: 0, skipped: "batch_undone")
            }
            let r = try write(actor: actor, intent: intent, continuing: revived, allowingUndoBatch: true) { w in
                try w.applyLinkPreviewChecked(itemId, preview, assets: assets, mode: mode, intoDeleted: intoDeleted)
            }
            return LinkPreviewOutcome(item: r.value.0, preview: preview, batch: r.batch, changeCount: r.changeCount,
                                      skipped: r.value.1 ?? (r.changeCount == 0 ? "unchanged" : nil))
        }
    }

    /// The batch that brought a card back after `undone` (a batch with a change on it) was undone: the newest
    /// change that turned the card from deleted (or absent) into alive, if its batch is applied or pending and is
    /// not `undone` itself. Nil when the card is deleted now or was never brought back.
    func revivalBatch(itemId: String, undone: String) throws -> String? {
        guard try item(itemId) != nil,
              try db.queryOne("SELECT 1 AS x FROM changes WHERE batch_id = ? AND entity = 'item' AND entity_id = ? LIMIT 1",
                              [undone, itemId]) != nil else { return nil }
        let rows = try db.query("SELECT * FROM changes WHERE entity = 'item' AND entity_id = ? ORDER BY seq DESC", [itemId])
        for change in rows.map(Change.init(row:)) {
            let wasAlive = change.before.map { $0["deleted"]?.boolValue != true } ?? false
            let isAlive = change.after.map { $0["deleted"]?.boolValue != true } ?? false
            guard isAlive, !wasAlive else { continue }
            guard change.batchId != undone, let b = try batch(change.batchId), b.status == .applied || b.status == .pending else { return nil }
            return b.id
        }
        return nil
    }
}

extension Writer {
    /// Writes a resolved preview into a link or video card (see `LinkPreviewMode`). Fields: link → `title`,
    /// `summary`, `siteName`, `imageURL`, `imageAssetId`, `iconAssetId`, `contentType`; video → `title`, `channel`,
    /// `imageURL`, `imageAssetId`. A link whose preview is a YouTube video becomes a video card. Throws
    /// `not_found` (card), `invalid` (not a link/video, or the card's URL is not the preview's).
    @discardableResult
    public func applyLinkPreview(_ itemId: String, _ preview: LinkPreview, assets: LinkPreviewAssets = LinkPreviewAssets(),
                                 mode: LinkPreviewMode = .fill) throws -> Item {
        try applyLinkPreview(to: try store.requireItem(itemId), preview, assets: assets, mode: mode)
    }

    /// `applyLinkPreview` on a card already read (it may be a deleted one: see `applyLinkPreviewChecked`).
    func applyLinkPreview(to before: Item, _ preview: LinkPreview, assets: LinkPreviewAssets, mode: LinkPreviewMode) throws -> Item {
        let itemId = before.id
        guard before.kind == .link || before.kind == .video else {
            throw LienzoError(.invalid, "card \(itemId) is a \(before.kind.rawValue), not a link", hint: "previews apply to link and video cards")
        }
        guard let url = before.content.url, URLTools.normalize(url) == preview.url else {
            throw LienzoError(.invalid, "card \(itemId) now points to another URL than the preview")
        }
        var item = before
        var c = item.content
        let fresh = mode == .refresh && preview.didFetch
        func set(_ field: inout String?, _ value: String?, placeholder: String? = nil) {
            if fresh {
                field = value
            } else if let value, field == nil || field == placeholder {
                field = value
            }
        }
        let imageAsset = assets.image?.id
        let iconAsset = assets.icon?.id
        // A refresh whose image download failed (the page still declares one) keeps the stored image and icon.
        let keepImage = fresh && preview.image == nil && preview.declaredImageURL != nil && (c.imageAssetId != nil || c.imageURL != nil)
        if preview.kind == .video, let vid = preview.videoId {
            if item.kind == .link {
                item.kind = .video
                if item.w == ItemKind.link.defaultWidth { item.w = ItemKind.video.defaultWidth }
                c.summary = nil; c.siteName = nil; c.iconAssetId = nil; c.contentType = nil
            }
            c.videoId = vid
            if fresh, preview.title == nil || c.titleEdited == true {} else { set(&c.title, preview.title) }
            set(&c.channel, preview.channel)
            if !keepImage || item.kind != before.kind {
                set(&c.imageURL, preview.imageURL, placeholder: YouTube.thumbnailURL(vid))
                set(&c.imageAssetId, imageAsset)
            }
        } else {
            guard item.kind == .link else {
                throw LienzoError(.invalid, "card \(itemId) is a video; its preview is not")
            }
            if fresh, preview.title == nil || c.titleEdited == true {} else { set(&c.title, preview.title) }
            set(&c.summary, preview.summary)
            set(&c.siteName, preview.siteName, placeholder: URL(string: url)?.host)
            if !keepImage {
                set(&c.imageURL, preview.imageURL)
                set(&c.imageAssetId, imageAsset)
                set(&c.iconAssetId, iconAsset)
            }
            set(&c.contentType, preview.contentType)
        }
        item.content = c
        return try commit(item: item, before: before)
    }

    /// `applyLinkPreview` that reports instead of throwing when the card is gone or points elsewhere. With
    /// `intoDeleted` (a fill continuing the card's creation), a card deleted meanwhile (its board still alive) still gets
    /// the preview, reported as `(nil, "deleted")`: undoing the delete then restores it with its preview (the write is
    /// a late preview fill, `PreviewFill`).
    func applyLinkPreviewChecked(_ itemId: String, _ preview: LinkPreview, assets: LinkPreviewAssets,
                                 mode: LinkPreviewMode, intoDeleted: Bool = false) throws -> (Item?, String?) {
        guard let current = try store.item(itemId, includeDeleted: intoDeleted),
              try !current.deleted || store.board(current.boardId) != nil else { return (nil, "deleted") }
        let gone = current.deleted
        guard current.kind == .link || (current.kind == .video && preview.kind == .video) else { return (gone ? nil : current, gone ? "deleted" : "not_a_link") }
        guard current.content.url.flatMap(URLTools.normalize) == preview.url else { return (gone ? nil : current, gone ? "deleted" : "url_changed") }
        let before = recordedChangeCount
        let item = try applyLinkPreview(to: current, preview, assets: assets, mode: mode)
        if gone { return (nil, "deleted") }
        return (item, recordedChangeCount == before ? "unchanged" : nil)
    }
}
