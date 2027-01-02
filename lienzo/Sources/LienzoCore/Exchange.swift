import Foundation

/// Export formats.
public enum ExportFormat: String, Codable, CaseIterable, Sendable {
    /// Markdown outline (same as `show --format md`).
    case md
    /// Archive structure without asset bytes.
    case json
    /// Archive with base64 asset bytes (`.lienzo` file).
    case lienzo
}

/// Asset entry of an archive.
public struct ArchiveAsset: Codable, Hashable, Sendable {
    public var id: String
    public var mime: String
    public var originalName: String?
    public var size: Int?
    public var width: Int?
    public var height: Int?
    /// Base64 bytes (nil in JSON exports).
    public var data: String?
}

/// `.lienzo` file / JSON export:
/// `{"format":"lienzo","version":1,"exportedAt":..., "root":"<boardId>", "boards":[...],
///   "items":[...], "connections":[...], "assets":[{"id","mime","originalName","data"}]}`.
/// Ref/board cards whose target is outside the archive carry the target title in `content.title`.
public struct LienzoArchive: Codable, Hashable, Sendable {
    public var format: String
    public var version: Int
    public var exportedAt: Date
    public var root: String
    public var boards: [Board]
    public var items: [Item]
    public var connections: [Connection]
    public var assets: [ArchiveAsset]

    public init(root: String, boards: [Board], items: [Item], connections: [Connection], assets: [ArchiveAsset],
                exportedAt: Date = Date()) {
        self.format = "lienzo"; self.version = 1; self.exportedAt = exportedAt; self.root = root
        self.boards = boards; self.items = items; self.connections = connections; self.assets = assets
    }

    /// Decodes and validates an archive.
    public static func decode(_ data: Data) throws -> LienzoArchive {
        let a: LienzoArchive
        do { a = try LienzoJSON.decoder.decode(LienzoArchive.self, from: data) } catch {
            throw LienzoError(.invalid, "not a valid .lienzo file: \(error.localizedDescription)")
        }
        guard a.format == "lienzo" else { throw LienzoError(.invalid, "unexpected format '\(a.format)'") }
        guard a.version <= 1 else { throw LienzoError(.invalid, "unsupported .lienzo version \(a.version)") }
        guard a.boards.contains(where: { $0.id == a.root }) else { throw LienzoError(.invalid, "archive root board missing") }
        return a
    }

    public func encoded(pretty: Bool = false) throws -> Data {
        try (pretty ? LienzoJSON.prettyEncoder : LienzoJSON.encoder).encode(self)
    }
}

/// Base64 accepted in `.lienzo` assets, identical on Swift and Kotlin: the standard alphabet, a length that is a
/// multiple of 4 and `=` padding only at the end (at most two). `Data(base64Encoded:)` alone also takes extra
/// padding (`YQ====`) and some `=` in the middle; Java's decoder takes missing padding.
public enum Base64Text {
    public static func isCanonical(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count % 4 == 0 else { return false }
        var padding = 0
        for b in bytes {
            if b == UInt8(ascii: "=") {
                padding += 1
                if padding > 2 { return false }
            } else if padding > 0 || !isAlphabet(b) {
                return false
            }
        }
        return true
    }

    static func isAlphabet(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 43 || b == 47
    }
}

/// Outcome of importing an archive.
public struct ArchiveImportResult: Codable, Hashable, Sendable {
    public var rootBoardId: String
    /// Old id -> new id for boards, items and connections.
    public var idMap: [String: String]
    public var boardCount: Int
    public var itemCount: Int
    public var connectionCount: Int
    public var assetCount: Int
    /// Card of the root board in the parent (when imported under a parent).
    public var rootCardId: String?
    /// `ref` card created on the `linkFrom` board.
    public var refCardId: String?
}

extension LienzoStore {
    // MARK: Export

    /// Builds an archive of a board (and all descendants when `withChildren`).
    public func exportArchive(boardId: String, withChildren: Bool = false, includeAssetData: Bool = true) throws -> LienzoArchive {
        try read {
            let root = try requireBoard(boardId)
            var boardIds = [root.id]
            if withChildren { boardIds += try descendantIds(of: root.id) }
            let included = Set(boardIds)
            var boards: [Board] = []
            var items: [Item] = []
            var connections: [Connection] = []
            for id in boardIds {
                guard var b = try board(id) else { continue }
                if b.id == root.id { b.parentId = nil }
                // Folders are local organization: archives never carry them.
                b.folderId = nil
                boards.append(b)
                for var i in try self.items(in: id) {
                    if (i.kind == .board || i.kind == .ref), let t = i.content.linkedBoardId, !included.contains(t) {
                        i.content.title = try targetTitle(boardId: t, itemId: i.content.linkedItemId)
                    }
                    items.append(i)
                }
                connections += try self.connections(in: id)
            }
            var assets: [ArchiveAsset] = []
            var seen: Set<String> = []
            // Image cards' pictures, then link/video preview images and site icons, in card order.
            let ids = items.flatMap { i -> [String] in
                switch i.kind {
                case .image: return [i.content.assetId].compactMap { $0 }
                case .link, .video: return [i.content.imageAssetId, i.content.iconAssetId].compactMap { $0 }
                default: return []
                }
            }
            for aid in ids {
                guard !seen.contains(aid), let a = try asset(aid) else { continue }
                seen.insert(aid)
                let data = includeAssetData ? (try? assetData(aid))?.base64EncodedString() : nil
                assets.append(ArchiveAsset(id: a.id, mime: a.mime, originalName: a.originalName, size: a.size,
                                           width: a.width, height: a.height, data: data))
            }
            return LienzoArchive(root: root.id, boards: boards, items: items, connections: connections, assets: assets)
        }
    }

    /// Exports a board as markdown, JSON (no asset bytes) or `.lienzo` (with assets).
    public func export(boardId: String, format: ExportFormat, withChildren: Bool = false) throws -> Data {
        switch format {
        case .md:
            return Data(try renderMarkdown(boardId: boardId, depth: withChildren ? Int.max : 0).utf8)
        case .json:
            return try exportArchive(boardId: boardId, withChildren: withChildren, includeAssetData: false).encoded(pretty: true)
        case .lienzo:
            return try exportArchive(boardId: boardId, withChildren: withChildren, includeAssetData: true).encoded()
        }
    }

    // MARK: Markdown outline

    /// Readable markdown outline of a board with ids: header (id, path, permission, counts), columns
    /// with their cards, free cards in reading order, connections, then (for `depth` > 0) summaries
    /// of linked child/ref boards down to `depth` levels. With `wikiIssues`, notes whose `[[wiki links]]`
    /// do not resolve get a `  ⚠ wiki link [[…]] unresolved|ambiguous: …` line (`show`, MCP `read_board`;
    /// exports leave it out).
    public func renderMarkdown(boardId: String, depth: Int = 0, wikiIssues: Bool = false) throws -> String {
        try read {
            var out = ""
            var visited: Set<String> = []
            try renderBoard(boardId, depth: depth, level: 1, wikiIssues: wikiIssues, into: &out, visited: &visited)
            return out
        }
    }

    /// Markdown line describing a wiki link that does not resolve.
    public static func wikiIssueLine(_ issue: WikiLinkIssue) -> String {
        switch issue.problem {
        case .unresolved:
            return "⚠ wiki link \(issue.text) unresolved"
        case .ambiguous:
            let options = (issue.candidates ?? []).map { c in
                (c.entity == "board" ? (c.path ?? c.title) : "\(c.path ?? "")#\(c.title)") + " `\(c.id)`"
            }
            return "⚠ wiki link \(issue.text) ambiguous: " + options.joined(separator: ", ")
        }
    }

    private func cardLine(_ i: Item, conns: [Connection], titles: [String: String], wikiIssues: Bool) throws -> [String] {
        let fallback = try displayTitle(of: i)
        let title = titles[i.id] ?? fallback
        var head = "- [\(i.kind.rawValue)] **\(title)** `\(i.id)`"
        if let c = i.color { head += " (\(c.rawValue))" }
        var lines: [String] = []
        switch i.kind {
        case .note:
            lines.append(head)
            let body = MarkdownText.lines(i.content.text ?? "").map(String.init)
            let rest = body.drop(while: { MarkdownText.strip($0).isEmpty }).dropFirst()
            for l in rest where !(l.trimmingCharacters(in: .whitespaces).isEmpty && rest.count == 1) {
                // Blank lines keep the paragraph break as a bare quote marker (no trailing space).
                lines.append(l.trimmingCharacters(in: .whitespaces).isEmpty ? "  >" : "  > " + l)
            }
            if wikiIssues {
                for issue in try wikiLinkIssues(of: i) { lines.append("  " + Self.wikiIssueLine(issue)) }
            }
        case .link:
            head += " — \(i.content.url ?? "")"
            lines.append(head)
            if let s = i.content.summary { lines.append("  > " + MarkdownText.snippet(s, maxLength: 200)) }
        case .video:
            lines.append(head + " — ▶ \(i.content.url ?? "")")
        case .image:
            var extra = ""
            if let a = i.content.assetId, let asset = try asset(a) {
                extra = " — image \(asset.width ?? 0)×\(asset.height ?? 0) \(asset.mime)"
            }
            lines.append(head + extra)
        case .board:
            if let t = i.content.linkedBoardId {
                lines.append(head + " — ▸ sub-board · \(try itemCount(in: t)) cards · \(try path(of: t))")
            } else { lines.append(head) }
        case .ref:
            if let t = i.content.linkedBoardId {
                var target = try path(of: t)
                if let tid = i.content.linkedItemId { target += "#\(tid)" }
                if try refTargetDeleted(i) { target += " (deleted)" }
                lines.append(head + " — ↗ \(target)")
            } else { lines.append(head) }
        case .column:
            lines.append(head)
        }
        let outgoing = conns.filter { $0.fromId == i.id }
        for c in outgoing {
            let label = c.label.map { " \"\($0)\"" } ?? ""
            lines.append("  → \(titles[c.toId] ?? c.toId) `\(c.toId)`\(label)")
        }
        return lines
    }

    private func renderBoard(_ boardId: String, depth: Int, level: Int, wikiIssues: Bool, into out: inout String, visited: inout Set<String>) throws {
        guard !visited.contains(boardId) else { return }
        visited.insert(boardId)
        let snap = try snapshot(of: boardId)
        let h = String(repeating: "#", count: min(level, 6))
        out += "\(h) \(snap.board.title)\n\n"
        out += "`\(snap.board.id)` · \(snap.path) · permission: \(snap.board.permission.rawValue) · \(snap.items.count) cards · \(snap.connections.count) connections\n\n"
        var titles: [String: String] = [:]
        for i in snap.items { titles[i.id] = try displayTitle(of: i) }
        let byId = Dictionary(uniqueKeysWithValues: snap.items.map { ($0.id, $0) })
        let top = snap.items.filter { $0.parentItemId == nil || byId[$0.parentItemId!] == nil }
        let columns = top.filter { $0.kind == .column }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        let free = top.filter { $0.kind != .column }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        let sub = String(repeating: "#", count: min(level + 1, 6))
        for col in columns {
            var head = "\(sub) Column: \(titles[col.id] ?? "") `\(col.id)`"
            if let c = col.color { head += " (\(c.rawValue))" }
            out += head + "\n\n"
            let kids = snap.items.filter { $0.parentItemId == col.id }.sorted { $0.sortIndex < $1.sortIndex }
            if kids.isEmpty { out += "_(empty)_\n" }
            for k in kids { out += try cardLine(k, conns: snap.connections, titles: titles, wikiIssues: wikiIssues).joined(separator: "\n") + "\n" }
            out += "\n"
        }
        if !free.isEmpty {
            if !columns.isEmpty { out += "\(sub) Cards\n\n" }
            for i in free { out += try cardLine(i, conns: snap.connections, titles: titles, wikiIssues: wikiIssues).joined(separator: "\n") + "\n" }
            out += "\n"
        }
        if snap.items.isEmpty { out += "_(empty board)_\n\n" }
        if !snap.connections.isEmpty {
            out += "\(sub) Connections\n\n"
            for c in snap.connections {
                let label = c.label.map { " — \"\($0)\"" } ?? ""
                out += "- \(titles[c.fromId] ?? c.fromId) `\(c.fromId)` → \(titles[c.toId] ?? c.toId) `\(c.toId)`\(label) `\(c.id)`\n"
            }
            out += "\n"
        }
        guard depth > 0 else { return }
        var linked: [String] = []
        for i in free + columns where i.kind == .board || i.kind == .ref {
            if let t = i.content.linkedBoardId, !linked.contains(t), !visited.contains(t), try board(t) != nil { linked.append(t) }
        }
        for t in linked {
            try renderBoard(t, depth: depth == Int.max ? depth : depth - 1, level: level + 1, wikiIssues: wikiIssues, into: &out, visited: &visited)
        }
    }
}

extension Writer {
    // MARK: Import .lienzo

    static func clampCoordinate(_ v: Double) -> Double {
        v.isFinite ? min(max(v, -Geometry.maxCoordinate), Geometry.maxCoordinate) : 0
    }

    /// Rewrites `lienzo://b/<board>[#<item>]` deep links whose ids were remapped by an import; ids
    /// that are not in the archive are left unchanged.
    static func remapDeepLinks(in text: String, map: [String: String]) -> String {
        guard text.contains("lienzo://b/") else { return text }
        let alphabet = Set(IDGenerator.alphabet)
        var out = ""
        var rest = Substring(text)
        while let r = rest.range(of: "lienzo://b/") {
            out += rest[..<r.upperBound]
            rest = rest[r.upperBound...]
            let board = rest.prefix { alphabet.contains($0) }
            out += map[String(board)] ?? String(board)
            rest = rest.dropFirst(board.count)
            if rest.first == "#" {
                let item = rest.dropFirst().prefix { alphabet.contains($0) }
                if !item.isEmpty {
                    out += "#" + (map[String(item)] ?? String(item))
                    rest = rest.dropFirst(1 + item.count)
                }
            }
        }
        return out + rest
    }

    /// Spacing of the creation times given to imported entities, in archive order (10 µs: distinct in a
    /// REAL column, 100 000 entities span one second).
    static let importTimeStep: TimeInterval = 1e-5
    /// Space left between what a board holds and the cards inserted below it (`importArchive` with `into`).
    public static let insertGap: Double = 80

    /// Imports an archive with NEW ids (all references remapped). The root board goes under
    /// `parentId` (with a board card at `placement`) or becomes a root. Assets are stored with
    /// sha256 dedupe. With `linkFrom`, a `ref` card to the imported root is added on that board.
    /// Cards pointing outside the archive keep their target when it exists in this library;
    /// otherwise ref cards become notes `↗ <title>` and board cards are dropped.
    /// With `into`, the cards of the archive's root land on that board, below what it holds, instead of on a new
    /// board (templates); the archive's other boards become its sub-boards.
    @discardableResult
    public func importArchive(_ archive: LienzoArchive, parentId: String?, linkFrom: String? = nil,
                              placement: Placement = .auto, into: String? = nil) throws -> ArchiveImportResult {
        if let parentId { _ = try store.requireBoard(parentId); try checkWritable(parentId) }
        if let linkFrom { _ = try store.requireBoard(linkFrom) }
        var shiftX = 0.0, shiftY = 0.0, baseZ = 0
        if let into {
            guard parentId == nil, linkFrom == nil else { throw LienzoError(.invalid, "`into` cannot be combined with a parent or a link") }
            _ = try store.requireBoard(into)
            try checkWritable(into)
            let there = try store.items(in: into)
            let existing = Rect.boundingBox(Array(Geometry.frames(of: there).values))
            if let incoming = Rect.boundingBox(Array(Geometry.frames(of: archive.items.filter { $0.boardId == archive.root }).values)) {
                shiftX = (existing?.x ?? 0) - incoming.x
                shiftY = (existing.map { $0.maxY + Self.insertGap } ?? 0) - incoming.y
            }
            // Inserted cards stack above the cards the board already has.
            baseZ = max(0, there.map(\.z).max() ?? 0)
        }
        var assetCount = 0
        for a in archive.assets {
            guard let b64 = a.data else { continue }
            guard Base64Text.isCanonical(b64), let data = Data(base64Encoded: b64) else {
                throw LienzoError(.invalid, "asset \(a.id) has invalid base64 data")
            }
            _ = try store.importAsset(data: data, originalName: a.originalName, mime: a.mime)
            assetCount += 1
        }
        var map: [String: String] = [:]
        for b in archive.boards { map[b.id] = (into != nil && b.id == archive.root) ? into! : IDGenerator.make() }
        for i in archive.items { map[i.id] = IDGenerator.make() }
        for c in archive.connections { map[c.id] = IDGenerator.make() }
        let boardIds = Set(archive.boards.map(\.id))

        // Boards: parents before children.
        var ordered: [Board] = []
        var placed: Set<String> = []
        var remaining = archive.boards
        while !remaining.isEmpty {
            let before = remaining.count
            remaining.removeAll { b in
                let ready = b.id == archive.root || b.parentId == nil || !boardIds.contains(b.parentId!) || placed.contains(b.parentId!)
                if ready { ordered.append(b); placed.insert(b.id) }
                return ready
            }
            if remaining.count == before {
                // Parent cycle among non-root boards (crafted file): hang them under the imported root.
                var detached = remaining
                for k in detached.indices { detached[k].parentId = archive.root }
                ordered += detached
                break
            }
        }
        // Creation times follow the archive order (boards, items and connections are each listed in creation
        // order by the exporter), so lists ordered by creation (`show`, `ls`, connections) read like the
        // original instead of falling back to the random new ids.
        // Parent of every imported board, in archive ids (the root's parent is outside the archive). A parent
        // that is not a board of the archive (missing, a card id, the board itself) becomes the imported root.
        var archiveParent: [String: String] = [:]
        for b in ordered where b.id != archive.root {
            if let p = b.parentId, p != b.id, boardIds.contains(p) { archiveParent[b.id] = p } else { archiveParent[b.id] = archive.root }
        }
        let now = Date()
        func createdAt(_ index: Int?) -> Date { now.addingTimeInterval(Double(index ?? 0) * Self.importTimeStep) }
        var boardIndex: [String: Int] = [:], itemIndex: [String: Int] = [:]
        for (k, b) in archive.boards.enumerated() where boardIndex[b.id] == nil { boardIndex[b.id] = k }
        for (k, i) in archive.items.enumerated() where itemIndex[i.id] == nil { itemIndex[i.id] = k }
        for b in ordered where !(into != nil && b.id == archive.root) {
            var n = b
            n.id = map[b.id]!
            n.title = Self.sanitizeTitle(b.title)
            n.parentId = b.id == archive.root ? parentId : map[archiveParent[b.id] ?? archive.root]
            // A folder named by a crafted archive means nothing here (folders are local).
            n.folderId = nil
            n.deleted = false
            n.createdAt = createdAt(boardIndex[b.id])
            n.version = 0
            try commit(board: n, before: nil)
        }
        var itemCount = 0
        // First occurrence of every archive card id (structure checks below look cards up by their old id).
        var archiveItems: [String: Item] = [:]
        for i in archive.items where archiveItems[i.id] == nil { archiveItems[i.id] = i }
        // Child boards that already got their `board` card (a board has one parent and one card in it).
        var boardsWithCard: Set<String> = []
        // Columns first so membership targets exist.
        for i in archive.items.sorted(by: { ($0.kind == .column ? 0 : 1) < ($1.kind == .column ? 0 : 1) }) {
            guard let newBoard = map[i.boardId], boardIds.contains(i.boardId) else { continue }
            var n = i
            n.id = map[i.id]!
            n.boardId = newBoard
            // Column membership only into a column of the same board; columns are never nested and a card is
            // never its own column (crafted files would otherwise hide cards that are drawn nowhere).
            n.parentItemId = nil
            if i.kind != .column, let p = i.parentItemId, p != i.id, let column = archiveItems[p],
               column.kind == .column, column.boardId == i.boardId {
                n.parentItemId = map[p]
            }
            let onRoot = into != nil && i.boardId == archive.root
            n.x = Self.clampCoordinate(onRoot ? i.x + shiftX : i.x); n.y = Self.clampCoordinate(onRoot ? i.y + shiftY : i.y)
            // Stacking order within the integer range of every other entry point (a crafted `Int.max` would make
            // the next card's `max(z) + 1` overflow; Kotlin stores z as a 32-bit Int).
            let maxZ = Int(Geometry.maxIntegerField)
            n.z = min(max(onRoot ? i.z.addingReportingOverflow(baseZ).partialValue : i.z, -maxZ), maxZ)
            n.w = i.w.isFinite && i.w > 0 ? min(i.w, Geometry.maxSize) : i.kind.defaultWidth
            if let h = i.h { n.h = h.isFinite && h > 0 ? min(h, Geometry.maxSize) : nil }
            if i.kind == .note, let text = i.content.text { n.content.text = Self.remapDeepLinks(in: text, map: map) }
            // Only text elements have a size, kept within its range.
            n.content.fontSize = i.kind == .note ? TextScale.sanitized(i.content.fontSize, look: i.content.look) : nil
            n.deleted = false
            n.createdAt = createdAt(itemIndex[i.id])
            n.version = 0
            if i.kind == .board || i.kind == .ref, let t = i.content.linkedBoardId {
                if boardIds.contains(t) {
                    n.content.linkedBoardId = map[t]
                    n.content.title = nil
                    if i.kind == .board {
                        // A `board` card must sit on its board's parent (one card per board); any other
                        // (a card on a descendant pointing back up, a second card) is a reference instead, so
                        // `rm --with-board` can never delete the board the card is on.
                        if t != archive.root, archiveParent[t] == i.boardId, !boardsWithCard.contains(t) {
                            boardsWithCard.insert(t)
                        } else {
                            n.kind = .ref
                        }
                        n.content.linkedItemId = nil
                    } else {
                        // A card target must be a card of the target board.
                        n.content.linkedItemId = i.content.linkedItemId.flatMap { tid in
                            archiveItems[tid].flatMap { $0.boardId == t ? map[tid] : nil }
                        }
                    }
                } else if try store.board(t) != nil {
                    if i.kind == .board {
                        // A board has a single parent; point at it with a reference instead.
                        n.kind = .ref
                    }
                    if let tid = i.content.linkedItemId, try store.item(tid) == nil { n.content.linkedItemId = nil }
                    n.content.title = nil
                } else if i.kind == .ref {
                    n.kind = .note
                    n.content = ItemContent(text: "↗ " + (i.content.title ?? t))
                } else {
                    continue
                }
            }
            // Preview image / site icon the archive did not carry: the card keeps its URLs without them.
            if i.kind == .link || i.kind == .video {
                if let a = n.content.imageAssetId, try store.asset(a) == nil { n.content.imageAssetId = nil }
                if let a = n.content.iconAssetId, try store.asset(a) == nil { n.content.iconAssetId = nil }
            }
            if i.kind == .image, let a = i.content.assetId, try store.asset(a) == nil {
                n.kind = .note
                n.content = ItemContent(text: "🖼 " + (i.content.title ?? "imagen no disponible (\(a.prefix(8)))"))
                n.h = nil
            }
            try commit(item: n, before: nil)
            itemCount += 1
        }
        var connectionCount = 0
        for (index, c) in archive.connections.enumerated() {
            // Both ends must be distinct cards imported on the connection's own board.
            guard boardIds.contains(c.boardId), let b = map[c.boardId], let f = map[c.fromId], let t = map[c.toId], f != t,
                  let from = try store.item(f), let to = try store.item(t), from.boardId == b, to.boardId == b else { continue }
            var n = c
            n.id = map[c.id]!; n.boardId = b; n.fromId = f; n.toId = t
            n.deleted = false; n.createdAt = createdAt(index); n.version = 0
            try commit(connection: n, before: nil)
            connectionCount += 1
        }
        let newRoot = map[archive.root]!
        var rootCard: Item?
        if let parentId { rootCard = try addBoardCard(for: newRoot, in: parentId, placement: placement, color: nil) }
        if into == nil { try reindexChildLink(boardId: newRoot) }
        var refCard: Item?
        if let linkFrom { refCard = try addRef(to: linkFrom, targetBoardId: newRoot) }
        return ArchiveImportResult(rootBoardId: newRoot, idMap: map, boardCount: into != nil ? ordered.count - 1 : ordered.count, itemCount: itemCount,
                                   connectionCount: connectionCount, assetCount: assetCount, rootCardId: rootCard?.id,
                                   refCardId: refCard?.id)
    }
}
