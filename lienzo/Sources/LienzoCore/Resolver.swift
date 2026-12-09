import Foundation

/// Result of resolving a reference string.
public enum ResolvedRef: Hashable, Sendable {
    /// `/` (the virtual root above all root boards).
    case root
    case board(Board)
    case item(Item)
    case connection(Connection)

    /// Id of the resolved entity (nil for root).
    public var id: String? {
        switch self {
        case .root: return nil
        case .board(let b): return b.id
        case .item(let i): return i.id
        case .connection(let c): return c.id
        }
    }

    /// Board containing the entity (the board itself for boards).
    public var boardId: String? {
        switch self {
        case .root: return nil
        case .board(let b): return b.id
        case .item(let i): return i.boardId
        case .connection(let c): return c.boardId
        }
    }
}

/// Reference resolution. Accepted forms (in this order):
/// 1. `/` -> root.
/// 2. Deep link `lienzo://b/<boardId>` or `lienzo://b/<boardId>#<itemId>`.
/// 3. Board path `/A/B` (titles along the parent chain; case-insensitive, accent-sensitive),
///    optionally followed by `#<card title or id>`.
/// 4. Exact id of a board, item or connection.
/// 5. Unique id prefix (>= 4 chars) across boards, items and connections.
/// 6. Board title, if unique.
/// 7. `<board-ref>#<card title or id>`.
/// 8. Card title or id inside `contextBoardId`, when given.
/// Deleted entities never resolve. Errors: `not_found`, `ambiguous` (with candidates), `invalid`.
extension LienzoStore {
    public func resolve(_ ref: String, contextBoardId: String? = nil) throws -> ResolvedRef {
        let s = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw LienzoError(.invalid, "empty reference") }
        if s == "/" { return .root }

        if let link = DeepLink.parse(s) {
            guard let b = try board(link.boardId) else { throw LienzoError.notFound("board", link.boardId) }
            guard let itemId = link.itemId else { return .board(b) }
            guard let i = try item(itemId), i.boardId == b.id else {
                throw LienzoError.notFound("card", "\(itemId) in board '\(b.title)'")
            }
            return .item(i)
        }

        if s.hasPrefix("/") {
            if let r = try resolvePathOrNil(s) { return r }
            // `/A/B#Card` with `#` splits, rightmost first.
            for idx in s.indices.reversed() where s[idx] == "#" {
                let left = String(s[..<idx]), right = String(s[s.index(after: idx)...])
                guard !right.isEmpty, case .board(let b)? = try resolvePathOrNil(left) else { continue }
                return .item(try findCard(right, in: b.id))
            }
            throw LienzoError.notFound("board path", s, hint: "use `lienzo tree` to see board paths")
        }

        if let e = try exactID(s) { return e }

        if IDGenerator.isPrefix(s) {
            let matches = try prefixMatches(s)
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 {
                throw LienzoError(.ambiguous, "id prefix '\(s)' matches \(matches.count) entities",
                                  hint: "use more characters of the id", candidates: try matches.map(candidate))
            }
        }

        let titled = try boardsTitled(s)
        if titled.count == 1 { return .board(titled[0]) }
        if titled.count > 1 {
            throw LienzoError(.ambiguous, "board title '\(s)' matches \(titled.count) boards",
                              hint: "use the board path or id", candidates: try titled.map { try candidate(.board($0)) })
        }

        if s.contains("#") {
            var firstError: LienzoError?
            for idx in s.indices where s[idx] == "#" {
                let left = String(s[..<idx]), right = String(s[s.index(after: idx)...])
                guard !left.isEmpty, !right.isEmpty else { continue }
                do {
                    guard case .board(let b) = try resolve(left) else { continue }
                    return .item(try findCard(right, in: b.id))
                } catch let e as LienzoError {
                    if firstError == nil || e.code == .ambiguous { firstError = e }
                }
            }
            if let firstError { throw firstError }
        }

        if let ctx = contextBoardId {
            do { return .item(try findCard(s, in: ctx)) } catch let e as LienzoError where e.code == .ambiguous { throw e } catch {}
        }

        throw LienzoError.notFound("reference", s, hint: "use a board path (/A/B), an id or id prefix, a board title, or <board>#<card title>")
    }

    /// Resolves to a board (items resolve to error `invalid`).
    public func resolveBoard(_ ref: String) throws -> Board {
        switch try resolve(ref) {
        case .board(let b): return b
        case .root: throw LienzoError(.invalid, "'/' is not a board", hint: "use a board path such as /Title")
        case .item(let i) where i.kind == .board || i.kind == .ref:
            // A board/ref card stands for its target board.
            if let id = i.content.linkedBoardId, let b = try board(id) { return b }
            throw LienzoError.notFound("board", ref)
        default: throw LienzoError(.invalid, "'\(ref)' is not a board")
        }
    }

    /// Resolves a parent reference: nil, empty or `/` -> nil (root); otherwise a board.
    public func resolveParent(_ ref: String?) throws -> Board? {
        guard let ref, !ref.trimmingCharacters(in: .whitespaces).isEmpty,
              ref.trimmingCharacters(in: .whitespaces) != "/" else { return nil }
        return try resolveBoard(ref)
    }

    /// Resolves to an item; plain card titles are looked up in `contextBoardId` when given.
    public func resolveItem(_ ref: String, contextBoardId: String? = nil) throws -> Item {
        switch try resolve(ref, contextBoardId: contextBoardId) {
        case .item(let i): return i
        case .board(let b):
            if let ctx = contextBoardId, let card = try findCardQuietly(ref, in: ctx) { return card }
            throw LienzoError(.invalid, "'\(ref)' is a board (\(b.id)), not a card", hint: "use <board>#<card title> or a card id")
        case .connection: throw LienzoError(.invalid, "'\(ref)' is a connection, not a card")
        case .root: throw LienzoError(.invalid, "'/' is not a card")
        }
    }

    /// Resolves to a connection (by id or id prefix).
    public func resolveConnection(_ ref: String) throws -> Connection {
        if case .connection(let c) = try resolve(ref) { return c }
        throw LienzoError(.invalid, "'\(ref)' is not a connection")
    }

    /// Resolves a batch by exact id or unique prefix (>= 4 chars).
    public func resolveBatch(_ ref: String) throws -> Batch {
        let s = ref.trimmingCharacters(in: .whitespaces)
        if let b = try batch(s) { return b }
        guard IDGenerator.isPrefix(s) else { throw LienzoError.notFound("batch", s) }
        let rows = try db.query("SELECT * FROM batches WHERE id LIKE ? LIMIT 20", [s + "%"]).map(Batch.init(row:))
        if rows.count == 1 { return rows[0] }
        if rows.isEmpty { throw LienzoError.notFound("batch", s) }
        throw LienzoError(.ambiguous, "batch prefix '\(s)' matches \(rows.count) batches",
                          candidates: rows.map { Candidate(id: $0.id, entity: "batch", title: $0.intent ?? "", path: nil) })
    }

    /// Finds a card in a board by id, id prefix or display title (case-insensitive, exact).
    public func findCard(_ ref: String, in boardId: String) throws -> Item {
        let s = ref.trimmingCharacters(in: .whitespaces)
        let items = try items(in: boardId)
        if let i = items.first(where: { $0.id == s }) { return i }
        if IDGenerator.isPrefix(s) {
            let m = items.filter { $0.id.hasPrefix(s) }
            if m.count == 1 { return m[0] }
        }
        let key = s.lowercased()
        var matches: [Item] = []
        for i in items where try displayTitle(of: i).lowercased() == key { matches.append(i) }
        if matches.count == 1 { return matches[0] }
        let boardTitle = try board(boardId)?.title ?? boardId
        if matches.count > 1 {
            throw LienzoError(.ambiguous, "card title '\(s)' matches \(matches.count) cards in '\(boardTitle)'",
                              hint: "use the card id", candidates: try matches.map { try candidate(.item($0)) })
        }
        throw LienzoError.notFound("card", "'\(s)' in board '\(boardTitle)'", hint: "use `lienzo ls <board>` to list cards")
    }

    func findCardQuietly(_ ref: String, in boardId: String) throws -> Item? {
        do { return try findCard(ref, in: boardId) } catch let e as LienzoError where e.code == .notFound || e.code == .ambiguous { return nil }
    }

    // MARK: - Internals

    private func resolvePathOrNil(_ path: String) throws -> ResolvedRef? {
        let comps = path.split(separator: "/", omittingEmptySubsequences: true).map {
            String($0).trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard !comps.isEmpty else { return .root }
        let all = try boards()
        var byParent: [String?: [Board]] = [:]
        let ids = Set(all.map(\.id))
        for b in all { byParent[b.parentId.flatMap { ids.contains($0) ? $0 : nil }, default: []].append(b) }
        var current: [Board] = (byParent[nil] ?? []).filter { $0.title.lowercased() == comps[0] }
        for c in comps.dropFirst() {
            current = current.flatMap { byParent[$0.id] ?? [] }.filter { $0.title.lowercased() == c }
        }
        if current.count == 1 { return .board(current[0]) }
        if current.count > 1 {
            throw LienzoError(.ambiguous, "path '\(path)' matches \(current.count) boards", hint: "use the board id",
                              candidates: try current.map { try candidate(.board($0)) })
        }
        return nil
    }

    private func exactID(_ s: String) throws -> ResolvedRef? {
        if let b = try board(s) { return .board(b) }
        if let i = try item(s) { return .item(i) }
        if let c = try connection(s) { return .connection(c) }
        return nil
    }

    private func prefixMatches(_ p: String) throws -> [ResolvedRef] {
        let like = p + "%"
        var r: [ResolvedRef] = []
        r += try db.query("SELECT \(boardColumns) FROM boards WHERE deleted = 0 AND id LIKE ? LIMIT 20", [like]).map { .board(Board(row: $0)) }
        r += try db.query("SELECT \(itemColumns) FROM items WHERE deleted = 0 AND id LIKE ? LIMIT 20", [like]).map { .item(Item(row: $0)) }
        r += try db.query("SELECT \(connectionColumns) FROM connections WHERE deleted = 0 AND id LIKE ? LIMIT 20", [like]).map { .connection(Connection(row: $0)) }
        return r
    }

    private func boardsTitled(_ title: String) throws -> [Board] {
        let key = title.lowercased()
        return try boards().filter { $0.title.lowercased() == key }
    }

    /// Candidate description for ambiguity errors.
    func candidate(_ r: ResolvedRef) throws -> Candidate {
        switch r {
        case .root: return Candidate(id: "/", entity: "root", title: "/", path: "/")
        case .board(let b): return Candidate(id: b.id, entity: "board", title: b.title, path: try path(of: b.id))
        case .item(let i): return Candidate(id: i.id, entity: "item", title: try displayTitle(of: i), path: try path(of: i.boardId))
        case .connection(let c): return Candidate(id: c.id, entity: "connection", title: c.label ?? "connection", path: try path(of: c.boardId))
        }
    }
}
