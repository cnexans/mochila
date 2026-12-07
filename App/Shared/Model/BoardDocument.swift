import CoreGraphics
import Foundation
import LienzoCore
import Observation

/// Preview data of a child board card.
struct BoardCardInfo: Hashable {
    struct Tile: Hashable {
        var kind: ItemKind
        var color: ItemColor?
        var title: String
    }

    var boardId: String
    var title: String
    var itemCount: Int
    var childCount: Int
    /// Up to `BoardCardInfo.previewLimit` cards of the child board in reading order.
    var preview: [Tile]
    /// False when the linked board was deleted.
    var exists: Bool

    static let previewLimit = 6
}

/// Target description of a reference card.
struct RefCardInfo: Hashable {
    var targetBoardId: String?
    var targetItemId: String?
    /// Target board title (or the archived title for dangling references).
    var boardTitle: String
    /// Target board path (`/A/B`).
    var path: String
    /// Title of the target card for card references.
    var cardTitle: String?
    /// False when the target board (or card) no longer exists.
    var exists: Bool
}

/// Data of an image card (file name, pixel size, asset location).
struct ImageCardInfo: Hashable {
    var title: String
    var assetURL: URL?
    var pixelWidth: Int?
    var pixelHeight: Int?
}

/// Stored preview files of a link or video card (`imageAssetId`, `iconAssetId` in the asset store), so
/// previews show offline and after a `.lienzo` import. Nil URLs: no such asset in this library.
struct LinkPreviewInfo: Hashable {
    var imageFile: URL?
    var iconFile: URL?
    /// Pixel size of the stored preview image (nil when unknown).
    var imagePixelWidth: Int?
    var imagePixelHeight: Int?
}

/// The board shown on the canvas: a LienzoCore snapshot plus everything the card views need
/// (titles of linked boards, previews) and the computed `CanvasLayout`.
@Observable
@MainActor
final class BoardDocument {
    private(set) var snapshot: BoardSnapshot?
    private(set) var ancestors: [Board] = []
    private(set) var itemsById: [String: Item] = [:]
    private(set) var connectionsById: [String: Connection] = [:]
    private(set) var boardCards: [String: BoardCardInfo] = [:]
    private(set) var refCards: [String: RefCardInfo] = [:]
    private(set) var images: [String: ImageCardInfo] = [:]
    /// Stored preview files of link / video cards that have them.
    private(set) var linkPreviews: [String: LinkPreviewInfo] = [:]
    private(set) var layout: CanvasLayout = .empty
    /// Bumped on every reload (views that cache derived data can key on it).
    private(set) var revision = 0
    /// Bumped whenever `layout` is recomputed (reloads and measured heights): a cheap equality key for
    /// views that draw every card (the minimap).
    private(set) var layoutRevision = 0

    @ObservationIgnored private var measuredHeights: [String: CGFloat] = [:]
    @ObservationIgnored private var pendingHeights: [String: CGFloat] = [:]
    @ObservationIgnored private var flushScheduled = false

    var board: Board? { snapshot?.board }
    var boardId: String? { snapshot?.board.id }
    var items: [Item] { snapshot?.items ?? [] }
    var connections: [Connection] { snapshot?.connections ?? [] }

    func item(_ id: String) -> Item? { itemsById[id] }

    /// Boards whose data the current board's board/ref cards display (titles, counts, previews).
    var linkedBoardIds: Set<String> {
        var ids = Set(boardCards.values.map(\.boardId))
        for info in refCards.values { if let b = info.targetBoardId { ids.insert(b) } }
        return ids
    }

    /// Cards that ref cards on the current board point at (their titles are shown).
    var refTargetItemIds: Set<String> {
        Set(refCards.values.compactMap(\.targetItemId))
    }

    /// Loads (or reloads) `boardId`. Throws `not_found` when the board no longer exists.
    func load(boardId: String, store: LienzoStore) throws {
        let switching = boardId != self.boardId
        let data = try store.read { () -> (BoardSnapshot, [Board], [String: BoardCardInfo], [String: RefCardInfo],
                                           [String: ImageCardInfo], [String: LinkPreviewInfo]) in
            let snapshot = try store.snapshot(of: boardId)
            let ancestors = try store.ancestors(of: boardId)
            var boards: [String: BoardCardInfo] = [:]
            var refs: [String: RefCardInfo] = [:]
            var images: [String: ImageCardInfo] = [:]
            var previews: [String: LinkPreviewInfo] = [:]
            for item in snapshot.items {
                switch item.kind {
                case .board: boards[item.id] = try Self.boardCardInfo(for: item, store: store)
                case .ref: refs[item.id] = try Self.refCardInfo(for: item, store: store)
                case .image: images[item.id] = try Self.imageInfo(for: item, store: store)
                case .link, .video: previews[item.id] = try Self.linkPreviewInfo(for: item, store: store)
                default: break
                }
            }
            return (snapshot, ancestors, boards, refs, images, previews)
        }
        if switching {
            measuredHeights.removeAll()
            pendingHeights.removeAll()
        }
        snapshot = data.0
        ancestors = data.1
        boardCards = data.2
        refCards = data.3
        images = data.4
        linkPreviews = data.5
        itemsById = Dictionary(data.0.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        connectionsById = Dictionary(data.0.connections.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Forget measurements of deleted cards.
        measuredHeights = measuredHeights.filter { itemsById[$0.key] != nil }
        relayout()
        revision += 1
    }

    /// Empties the document (no board selected).
    func clear() {
        snapshot = nil
        ancestors = []
        itemsById = [:]
        connectionsById = [:]
        boardCards = [:]
        refCards = [:]
        images = [:]
        linkPreviews = [:]
        measuredHeights = [:]
        layout = .empty
        layoutRevision += 1
        revision += 1
    }

    // MARK: Measured heights

    /// Rendered height (world points) of an auto-height card. Updates are coalesced into one
    /// relayout per run loop turn.
    func reportMeasuredHeight(_ height: CGFloat, for id: String) {
        guard height.isFinite, height > 0 else { return }
        let current = pendingHeights[id] ?? measuredHeights[id]
        if let current, abs(current - height) < 0.5 { return }
        pendingHeights[id] = height
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flushMeasuredHeights() }
        }
    }

    private func flushMeasuredHeights() {
        flushScheduled = false
        guard !pendingHeights.isEmpty else { return }
        var changed = false
        for (id, h) in pendingHeights where itemsById[id] != nil {
            if let old = measuredHeights[id], abs(old - h) < 0.5 { continue }
            measuredHeights[id] = h
            changed = true
        }
        pendingHeights.removeAll()
        if changed { relayout() }
    }

    private func relayout() {
        layout = CanvasLayout(items: items, measured: measuredHeights)
        layoutRevision += 1
    }

    // MARK: Derived data

    private static func boardCardInfo(for item: Item, store: LienzoStore) throws -> BoardCardInfo {
        guard let linked = item.content.linkedBoardId, let board = try store.board(linked) else {
            return BoardCardInfo(boardId: item.content.linkedBoardId ?? "", title: item.content.title ?? "Tablero eliminado",
                                 itemCount: 0, childCount: 0, preview: [], exists: false)
        }
        // Count + a limited query: a board card must not load its whole board on every reload.
        let topLevel = try store.previewItems(in: linked, limit: BoardCardInfo.previewLimit)
        var tiles: [BoardCardInfo.Tile] = []
        for child in topLevel {
            let title: String
            switch child.kind {
            case .board, .ref: title = (try? store.displayTitle(of: child)) ?? ""
            default: title = child.intrinsicTitle ?? ""
            }
            tiles.append(.init(kind: child.kind, color: child.color, title: title))
        }
        return BoardCardInfo(boardId: linked, title: board.title, itemCount: try store.itemCount(in: linked),
                             childCount: try store.children(of: linked).count, preview: tiles, exists: true)
    }

    private static func refCardInfo(for item: Item, store: LienzoStore) throws -> RefCardInfo {
        guard let linked = item.content.linkedBoardId, let board = try store.board(linked) else {
            return RefCardInfo(targetBoardId: item.content.linkedBoardId, targetItemId: item.content.linkedItemId,
                               boardTitle: item.content.title ?? "Tablero eliminado", path: "", cardTitle: nil, exists: false)
        }
        var cardTitle: String?
        var exists = true
        if let targetItem = item.content.linkedItemId {
            if let target = try store.item(targetItem), target.boardId == linked {
                cardTitle = try store.displayTitle(of: target)
            } else {
                exists = false
                cardTitle = "Tarjeta eliminada"
            }
        }
        return RefCardInfo(targetBoardId: linked, targetItemId: item.content.linkedItemId, boardTitle: board.title,
                           path: try store.path(of: linked), cardTitle: cardTitle, exists: exists)
    }

    /// Stored preview files of a link / video card; nil when it has none in this library.
    static func linkPreviewInfo(for item: Item, store: LienzoStore) throws -> LinkPreviewInfo? {
        let image = try item.content.imageAssetId.flatMap { try store.asset($0) }
        let icon = try item.content.iconAssetId.flatMap { try store.asset($0) }
        guard image != nil || icon != nil else { return nil }
        return LinkPreviewInfo(imageFile: image.map { store.assetURL($0.id) }, iconFile: icon.map { store.assetURL($0.id) },
                               imagePixelWidth: image?.width, imagePixelHeight: image?.height)
    }

    private static func imageInfo(for item: Item, store: LienzoStore) throws -> ImageCardInfo {
        guard let assetId = item.content.assetId else {
            return ImageCardInfo(title: item.content.title ?? "Imagen", assetURL: nil, pixelWidth: nil, pixelHeight: nil)
        }
        let asset = try store.asset(assetId)
        let title = item.content.title.flatMap { $0.isEmpty ? nil : $0 } ?? asset?.originalName ?? "Imagen"
        return ImageCardInfo(title: title, assetURL: asset == nil ? nil : store.assetURL(assetId),
                             pixelWidth: asset?.width, pixelHeight: asset?.height)
    }
}
