import Foundation
import LienzoCore

/// Where and how a new card goes.
struct CardInput {
    var at: (Double, Double)?
    var near: String?
    var dir: PlacementDirection?
    /// Column (card reference) to put the card in.
    var column: String?
    var columnIndex: Int?
    var color: ItemColor?
    var w: Double?
    var h: Double?
}

/// Target of a `move`.
enum MoveSpec {
    case to(Double, Double)
    case by(Double, Double)
    case near(String, PlacementDirection)
    case into(String, Int?)
    case out
    case board(String)
}

extension LienzoService {
    // MARK: - Boards

    func createBoard(title: String, parent: String?, input: CardInput = CardInput()) throws -> Output {
        let parentBoard = try store.resolveParent(parent)
        var placement: Placement = .auto
        if let parentBoard {
            placement = try self.placement(at: input.at, near: input.near, dir: input.dir, boardId: parentBoard.id)
        } else if input.at != nil || input.near != nil {
            throw LienzoError(.invalid, "position options need a parent board (the board card lives in the parent)")
        }
        let r = try write { w in
            try w.createBoard(title: title, parentId: parentBoard?.id, placement: placement, cardColor: input.color)
        }
        let path = try store.path(of: r.value.board.id)
        var payload: [String: JSONValue] = ["board": try .encode(r.value.board), "path": .string(path),
                                            "deepLink": .string(r.value.board.deepLink)]
        if let card = r.value.card { payload["card"] = try .encode(card) }
        var text = "Created board \(path) \(Text.id(r.value.board.id))"
        if let card = r.value.card { text += " (card \(Text.id(card.id)) at \(Text.position(card.x, card.y)) in the parent)" }
        return Output(json: envelope(r, payload), text: text + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func renameBoard(_ ref: String, title: String) throws -> Output {
        let board = try store.resolveBoard(ref)
        let r = try write { w in try w.renameBoard(board.id, title: title) }
        let path = try store.path(of: board.id)
        return Output(json: envelope(r, ["board": try .encode(r.value), "path": .string(path)]),
                      text: "Renamed board to \(path)" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func deleteBoard(_ ref: String) throws -> Output {
        let board = try store.resolveBoard(ref)
        let path = try store.path(of: board.id)
        let r = try write { w in try w.deleteBoard(board.id) }
        let d = r.value
        return Output(json: envelope(r, ["deleted": try .encode(d), "path": .string(path)]),
                      text: "Deleted board \(path): \(d.boards.count) board(s), \(d.items.count) card(s), \(d.connections.count) connection(s)"
                          + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func setPermission(_ ref: String, _ permission: BoardPermission) throws -> Output {
        let board = try store.resolveBoard(ref)
        let r = try write { w in try w.setPermission(board.id, permission) }
        return Output(json: envelope(r, ["board": try .encode(r.value), "path": .string(try store.path(of: board.id))]),
                      text: "Permission of \(try store.path(of: board.id)) is now \(permission.rawValue)"
                          + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func moveBoard(_ ref: String, parent: String) throws -> Output {
        let board = try store.resolveBoard(ref)
        let target = try store.resolveParent(parent)
        let r = try write { w in try w.moveBoard(board.id, toParent: target?.id) }
        let path = try store.path(of: board.id)
        return Output(json: envelope(r, ["board": try .encode(r.value), "path": .string(path)]),
                      text: "Moved board to \(path)" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    // MARK: - Cards

    func newItem(kind: ItemKind, content: ItemContent, input: CardInput, boardId: String) throws -> NewItem {
        var spec = NewItem(kind: kind, content: content, color: input.color, w: input.w, h: input.h,
                           placement: try placement(at: input.at, near: input.near, dir: input.dir, boardId: boardId))
        if let col = input.column {
            spec.columnId = try item(col, in: boardId).id
            spec.columnIndex = input.columnIndex
        }
        return spec
    }

    func itemOutput(_ r: WriteResult<Item>, verb: String) -> Output {
        let it = r.value
        let t = title(of: it)
        let path = boardPath(it.boardId)
        let payload: [String: JSONValue] = ["item": (try? .encode(it)) ?? .null, "title": .string(t), "path": .string(path),
                                            "deepLink": .string(it.deepLink)]
        return Output(json: envelope(r, payload),
                      text: "\(verb) \(Render.item(it, title: t)) on \(path)" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func addCard(board ref: String, kind: ItemKind, content: ItemContent, input: CardInput) throws -> Output {
        let board = try store.resolveBoard(ref)
        let spec = try newItem(kind: kind, content: content, input: input, boardId: board.id)
        let r = try write { w in try w.addItem(to: board.id, spec) }
        return itemOutput(r, verb: "Added")
    }

    func addNote(board: String, text: String, element: String? = nil, input: CardInput) throws -> Output {
        guard let preset = try element.map(ElementPreset.required) else {
            return try addCard(board: board, kind: .note, content: ItemContent(text: text), input: input)
        }
        var input = input
        input.w = input.w ?? preset.width
        return try addCard(board: board, kind: .note, content: preset.content(text: text), input: input)
    }

    func addColumn(board: String, title: String, input: CardInput) throws -> Output {
        try addCard(board: board, kind: .column, content: ItemContent(title: title), input: input)
    }

    /// Link card (YouTube URLs become video cards). The card is written at once (placeholder: URL, host); then,
    /// unless fetching is off, its preview (title, summary, image, icon…) is resolved and written into the SAME
    /// batch, so one undo removes both. A given `title` is kept.
    func addLink(board ref: String, url raw: String, title: String?, input: CardInput) throws -> Output {
        guard let url = URLTools.normalize(raw) else {
            throw LienzoError(.invalid, "not a valid URL: \(raw)", hint: "example: https://example.com/article")
        }
        let board = try store.resolveBoard(ref)
        var spec = try newItem(kind: .link, content: ItemContent(), input: input, boardId: board.id)
        spec.content = NewItem.link(url, title: nonEmpty(title), placement: spec.placement).content
        var r = try write { w in try w.addItem(to: board.id, spec) }
        if let filled = try fillPreviews([r.value.id], continuing: r.batch).first {
            if let item = filled.item { r.value = item }
            r.changeCount += filled.changeCount
            if let b = filled.batch { r.batch = b }
        }
        return itemOutput(r, verb: "Added")
    }

    /// Fills the previews of freshly created link/video cards into their creation batch (no-op when fetching
    /// is off). Network problems never fail the command: the card keeps what it has.
    func fillPreviews(_ ids: [String], continuing batch: Batch?) throws -> [LinkPreviewOutcome] {
        let previewer = self.fetcher
        guard previewer.isEnabled, !ids.isEmpty else { return [] }
        let store = self.store, actor = self.actor, batchId = batch?.id, intent = nonEmpty(intent)
        return try AsyncBridge.run {
            try await store.fillLinkPreviews(itemIds: ids, actor: actor, continuing: batchId, intent: intent, using: previewer)
        }
    }

    /// Link/video cards whose URL `batch` changed (an `edit --url`, a plan `edit` op, MCP `update_items` with a `url`),
    /// still alive, in change order. Their old preview was cleared by the edit (title, image, icon…): `fillPreviews`
    /// fetches the new page's into the same batch, as `add link` does.
    func repointedLinks(in batch: Batch?, excluding: Set<String> = []) throws -> [String] {
        guard let batch else { return [] }
        var ids: [String] = []
        for change in try store.changes(inBatch: batch.id) where change.entity == .item && change.op == .update {
            guard !excluding.contains(change.entityId), !ids.contains(change.entityId),
                  let before = try? change.before?.decode(Item.self), let after = try? change.after?.decode(Item.self),
                  after.kind == .link || after.kind == .video, before.content.url != after.content.url else { continue }
            ids.append(change.entityId)
        }
        return try ids.filter { try store.item($0) != nil }
    }

    /// `fillPreviews` of the link/video cards whose URL `r`'s batch changed; the outcomes are added to `r` (changes,
    /// batch). Returns the cards as they are after the fill, by id.
    func refetchRepointed<T>(_ r: inout WriteResult<T>) throws -> [String: Item] {
        let ids = try repointedLinks(in: r.batch)
        var filled: [String: Item] = [:]
        for outcome in try fillPreviews(ids, continuing: r.batch) {
            r.changeCount += outcome.changeCount
            if let b = outcome.batch { r.batch = b }
            if let item = outcome.item { filled[item.id] = item }
        }
        return filled
    }

    /// `lienzo refresh <card>` / MCP `refresh_link`: fetches the preview again and replaces it (one batch).
    func refreshLink(_ ref: String) throws -> Output {
        let it = try item(ref)
        guard it.kind == .link || it.kind == .video else {
            throw LienzoError(.invalid, "'\(ref)' is a \(it.kind.rawValue) card, not a link", hint: "refresh works on link and video cards")
        }
        let previewer = self.fetcher
        guard previewer.isEnabled else {
            throw LienzoError(.network, "network disabled (LIENZO_NO_NETWORK)", hint: "unset LIENZO_NO_NETWORK to fetch the preview again")
        }
        let store = self.store, actor = self.actor
        let intent = nonEmpty(intent) ?? "Actualizar vista previa"
        let outcome = try AsyncBridge.run {
            try await store.fillLinkPreview(itemId: it.id, actor: actor, intent: intent, mode: .refresh, using: previewer)
        }
        let current = outcome.item ?? it
        let r = WriteResult(value: current, batch: outcome.batch, changeCount: outcome.changeCount, boardIds: [current.boardId])
        var out = itemOutput(r, verb: outcome.changed ? "Refreshed" : "Unchanged")
        out.json = out.json.merging(["source": .optString(outcome.preview?.source.rawValue), "updated": .bool(outcome.changed)])
        if outcome.preview?.didFetch == false { out.text += "\n(the page could not be read; kept the card's data)" }
        return out
    }

    /// Imports a local file or downloads an http(s) image as an asset. With `requireImage` (every caller
    /// that makes an image card) non-image content is rejected before it is stored: no orphan asset.
    func importAsset(source: String, requireImage: Bool = true) throws -> Asset {
        if Parse.isRemoteURL(source) {
            guard let url = URL(string: source) else { throw LienzoError(.invalid, "not a valid URL: \(source)") }
            let store = self.store
            return try AsyncBridge.run { try await store.importAsset(remoteURL: url, using: LinkPreviewer(), requireImage: requireImage) }
        }
        let url = Parse.fileURL(source)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LienzoError(.notFound, "file not found: \(url.path)")
        }
        return try store.importAsset(fileURL: url, requireImage: requireImage)
    }

    func addImage(board ref: String, source: String, title: String?, input: CardInput) throws -> Output {
        let board = try store.resolveBoard(ref)
        let asset = try importAsset(source: source)
        let spec = try newItem(kind: .image, content: ItemContent(title: title, assetId: asset.id), input: input, boardId: board.id)
        let r = try write { w in try w.addItem(to: board.id, spec) }
        return itemOutput(r, verb: "Added")
    }

    func link(board ref: String, to target: String, input: CardInput) throws -> Output {
        let board = try store.resolveBoard(ref)
        let t = try refTarget(target)
        let spec = try newItem(kind: .ref, content: ItemContent(linkedBoardId: t.board.id, linkedItemId: t.item?.id),
                               input: input, boardId: board.id)
        let r = try write { w in try w.addItem(to: board.id, spec) }
        return itemOutput(r, verb: "Linked")
    }

    func edit(_ ref: String, patch: ItemPatch, column: String?, columnIndex: Int?) throws -> Output {
        let it = try item(ref)
        guard !patch.isEmpty || column != nil else {
            throw LienzoError(.invalid, "nothing to edit", hint: "pass --text, --title, --url, --color, --w, --h, --x, --y or --in")
        }
        let columnId = try column.map { try item($0, in: it.boardId).id }
        var r = try write { w -> Item in
            var result = it
            if !patch.isEmpty { result = try w.editItem(it.id, patch) }
            if let columnId { result = try w.moveItems([it.id], to: .intoColumn(columnId: columnId, index: columnIndex))[0] }
            return result
        }
        // A new URL: the new page's preview lands in the same batch (unless --no-fetch / LIENZO_NO_NETWORK).
        if let filled = try refetchRepointed(&r)[it.id] { r.value = filled }
        return itemOutput(r, verb: "Edited")
    }

    func move(_ refs: [String], to spec: MoveSpec) throws -> Output {
        guard let first = refs.first else { throw LienzoError(.invalid, "move needs at least one card") }
        let firstItem = try item(first)
        let ids = try [firstItem.id] + refs.dropFirst().map { try item($0, in: firstItem.boardId).id }
        let target: MoveTarget
        switch spec {
        case .to(let x, let y): target = .to(x: x, y: y)
        case .by(let dx, let dy): target = .by(dx: dx, dy: dy)
        case .near(let ref, let dir): target = .near(itemId: try item(ref, in: firstItem.boardId).id, direction: dir)
        case .into(let ref, let index): target = .intoColumn(columnId: try item(ref, in: firstItem.boardId).id, index: index)
        case .out: target = .outOfColumn
        case .board(let ref): target = .board(boardId: try store.resolveBoard(ref).id, placement: .auto)
        }
        let r = try write { w in try w.moveItems(ids, to: target) }
        let lines = r.value.map { "  " + Render.item($0, title: title(of: $0)) }
        return Output(json: envelope(r, ["items": try .encode(r.value)]),
                      text: "Moved \(r.value.count) card\(r.value.count == 1 ? "" : "s")" + Text.batchSuffix(batch: r.batch, changes: r.changeCount)
                          + "\n" + lines.joined(separator: "\n"))
    }

    func connect(from: String, to: String, label: String?, color: ItemColor?, style: ConnectionStyle?,
                 shape: ConnectionShape? = nil) throws -> Output {
        let a = try item(from)
        let b = try item(to, in: a.boardId)
        let r = try write { w in try w.connect(from: a.id, to: b.id, label: nonEmpty(label), color: color, style: style, shape: shape) }
        let c = r.value
        var text = "Connected \(Text.quote(Text.line(title(of: a), max: 40))) → \(Text.quote(Text.line(title(of: b), max: 40))) \(Text.id(c.id))"
        if let l = c.label { text += " \(Text.quote(l))" }
        return Output(json: envelope(r, ["connection": try .encode(c)]),
                      text: text + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func disconnect(_ first: String, _ second: String?) throws -> Output {
        let r: WriteResult<[Connection]>
        if let second {
            let a = try item(first)
            let b = try item(second, in: a.boardId)
            r = try write { w in try w.disconnect(from: a.id, to: b.id) }
        } else {
            switch try store.resolve(first) {
            case .connection(let c): r = try write { w in [try w.disconnect(c.id)] }
            case .item(let i):
                throw LienzoError(.invalid, "'\(first)' is a card (\(i.id)), not a connection",
                                  hint: "pass a connection id, or two cards: lienzo disconnect <from> <to>")
            default:
                throw LienzoError(.invalid, "'\(first)' is not a connection", hint: "pass a connection id or two cards")
            }
        }
        return Output(json: envelope(r, ["connections": try .encode(r.value)]),
                      text: "Removed \(r.value.count) connection\(r.value.count == 1 ? "" : "s")" + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    /// Deletes cards/connections. Boards are only deleted when `allowBoards` (MCP `delete` with `withBoards`).
    func delete(_ refs: [String], withBoards: Bool, allowBoards: Bool = false) throws -> Output {
        guard !refs.isEmpty else { throw LienzoError(.invalid, "nothing to delete") }
        var ids: [String] = []
        var boards: [String] = []
        for ref in refs {
            switch try store.resolve(ref) {
            case .item(let i): ids.append(i.id)
            case .connection(let c): ids.append(c.id)
            case .board(let b):
                guard allowBoards && withBoards else {
                    throw LienzoError(.invalid, "'\(ref)' is a board (\(b.id))",
                                      hint: allowBoards ? "set withBoards: true to delete boards" : "delete boards with: lienzo board rm \(b.id)")
                }
                boards.append(b.id)
            case .root: throw LienzoError(.invalid, "cannot delete '/'")
            }
        }
        let r = try write { w -> DeleteResult in
            var result = DeleteResult()
            if !ids.isEmpty {
                let d = try w.delete(ids, withBoards: withBoards)
                result.items += d.items; result.connections += d.connections; result.boards += d.boards
            }
            for b in boards where try store.board(b) != nil {
                let d = try w.deleteBoard(b)
                result.items += d.items.filter { !result.items.contains($0) }
                result.connections += d.connections.filter { !result.connections.contains($0) }
                result.boards += d.boards.filter { !result.boards.contains($0) }
            }
            return result
        }
        let d = r.value
        return Output(json: envelope(r, ["deleted": try .encode(d)]),
                      text: "Deleted \(d.items.count) card(s), \(d.connections.count) connection(s), \(d.boards.count) board(s)"
                          + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func layout(board ref: String, mode: LayoutMode, items: [String]?) throws -> Output {
        let board = try store.resolveBoard(ref)
        let ids = try items.map { try $0.map { try item($0, in: board.id).id } }
        let r = try write { w in try w.autoLayout(board: board.id, mode: mode, itemIds: ids) }
        return Output(json: envelope(r, ["moved": .int(r.value.count), "items": try .encode(r.value)]),
                      text: "Laid out \(r.value.count) card(s) on \(try store.path(of: board.id)) (\(mode.rawValue))"
                          + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    // MARK: - Plans

    /// Applies a plan as one batch. `dryRun` validates everything and rolls back.
    func apply(_ plan: Plan, board: String?, dryRun: Bool) throws -> Output {
        var result: PlanResult
        if dryRun {
            guard let ref = board ?? plan.board else { throw LienzoError(.invalid, "apply needs a board") }
            let target = try store.resolveBoard(ref)
            let marker = "dry run: rolled back"
            var captured: PlanResult?
            do {
                try store.write(actor: actor, intent: nonEmpty(intent) ?? plan.intent) { w in
                    var r = try w.apply(plan, boardId: target.id)
                    r.batch = nil
                    r.changes = w.recordedChangeCount
                    captured = r
                    throw LienzoError(.invalid, marker)
                }
            } catch let e as LienzoError where e.message == marker && captured != nil {}
            result = captured!
        } else {
            result = try store.apply(plan, board: board, actor: actor, intent: nonEmpty(intent))
            // Link/video cards are written at once; their previews land in the same batch, and so do those of cards an
            // `edit` op pointed at another URL.
            let links = result.created.filter { $0.entity == .item && ($0.kind == .link || $0.kind == .video) }.map(\.id)
            let batch = try result.batch.flatMap { try store.batch($0) }
            let repointed = try repointedLinks(in: batch, excluding: Set(result.created.map(\.id)))
            let filled = try fillPreviews(links + repointed, continuing: batch)
            for outcome in filled where outcome.changeCount > 0 {
                result.changes += outcome.changeCount
                if let status = outcome.batch?.status { result.status = status }
            }
        }
        var json = try JSONValue.encode(result)
        json = json.merging(["dryRun": .bool(dryRun), "status": .optString(result.status?.rawValue),
                             "batch": .optString(result.batch)])
        var lines = [dryRun ? "Dry run OK: \(plan.ops.count) op(s) would make \(result.changes) change(s); nothing written"
                            : "Applied \(plan.ops.count) op(s): \(result.changes) change(s)"
                     + (result.batch.map { " · batch \($0)" } ?? "")
                     + (result.status == .pending ? " · PENDING approval in the app" : "")]
        for c in result.created {
            let name = c.ref.map { "$\($0)" } ?? "op #\(c.op)"
            lines.append("  \(Text.pad(name, 14)) → \(c.id) (\(c.kind?.rawValue ?? c.entity.rawValue))")
        }
        return Output(json: json, text: lines.joined(separator: "\n"))
    }

    // MARK: - Import / export

    func importMarkdown(_ markdown: String, board: String?, title: String?, parent: String?, mode: MarkdownImportMode) throws -> Output {
        let boardId = try board.map { try store.resolveBoard($0).id }
        if boardId != nil && parent != nil {
            throw LienzoError(.invalid, "use --board (import into an existing board) or --parent (new board under a parent), not both")
        }
        let parentId = try store.resolveParent(parent)?.id
        let r = try write { w in
            try w.importMarkdown(markdown, boardId: boardId, title: nonEmpty(title), parentId: parentId, mode: mode)
        }
        let m = r.value
        let path = try store.path(of: m.boardId)
        let json = envelope(r, ["boardId": .string(m.boardId), "path": .string(path), "createdBoard": .bool(m.createdBoard),
                                "itemIds": try .encode(m.itemIds), "connectionIds": try .encode(m.connectionIds),
                                "mode": .string(mode.rawValue)])
        return Output(json: json,
                      text: "Imported \(m.itemIds.count) card(s) and \(m.connectionIds.count) connection(s) as \(mode.rawValue) into \(path)"
                          + (m.createdBoard ? " (new board \(Text.id(m.boardId)))" : "") + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func importArchive(_ data: Data, parent: String?, linkFrom: String?) throws -> Output {
        let archive = try LienzoArchive.decode(data)
        let parentId = try store.resolveParent(parent)?.id
        let linkFromId = try linkFrom.map { try store.resolveBoard($0).id }
        let r = try write { w in try w.importArchive(archive, parentId: parentId, linkFrom: linkFromId) }
        let a = r.value
        let path = try store.path(of: a.rootBoardId)
        var payload = try JSONValue.encode(a).objectValue ?? [:]
        payload["path"] = .string(path)
        var text = "Imported \(path) \(Text.id(a.rootBoardId)): \(a.boardCount) board(s), \(a.itemCount) card(s), "
            + "\(a.connectionCount) connection(s), \(a.assetCount) asset(s)"
        if let ref = a.refCardId { text += "; ref card \(Text.id(ref))" }
        return Output(json: envelope(r, payload), text: text + Text.batchSuffix(batch: r.batch, changes: r.changeCount))
    }

    func export(board ref: String, format: ExportFormat, withChildren: Bool) throws -> (board: Board, data: Data) {
        let board = try store.resolveBoard(ref)
        return (board, try store.export(boardId: board.id, format: format, withChildren: withChildren))
    }

    // MARK: - Batches

    func undoOutput(_ r: WriteResult<UndoReport>, verb: String) throws -> Output {
        let rep = r.value
        let json = envelope(r, [
            "undoneBatchId": .string(rep.undoneBatchId), "undoBatchId": .optString(rep.undoBatchId),
            "undoneStatus": .string(rep.status.rawValue), "restored": try .encode(rep.restored),
            "conflicts": try .encode(rep.conflicts), "cascaded": try .encode(rep.cascaded),
        ])
        var lines = ["\(verb) batch \(rep.undoneBatchId) (now \(rep.status.rawValue)): \(rep.restored.count) entit\(rep.restored.count == 1 ? "y" : "ies") restored"
                     + (rep.undoBatchId.map { " · undo batch \($0)" } ?? "")]
        for c in rep.conflicts {
            lines.append("  conflict: \(c.entity.rawValue) \(c.entityId) — \(c.reason)")
        }
        for c in rep.cascaded {
            lines.append("  also removed: \(c.entity.rawValue) \(c.id) (attached to a removed card)")
        }
        return Output(json: json, text: lines.joined(separator: "\n"))
    }

    /// `undo`: when every entity of the batch conflicts, nothing is undone (no batch is written, the
    /// batch keeps its status) and the command fails with `conflict` (exit 7) listing the conflicts.
    func undo(_ ref: String) throws -> Output {
        let batch = try store.resolveBatch(ref)
        let r = try write { w in try w.undoBatch(batch.id) }
        let rep = r.value
        if rep.restored.isEmpty && !rep.conflicts.isEmpty {
            let details = rep.conflicts.prefix(5).map { "\($0.entity.rawValue) \($0.entityId): \($0.reason)" }
            let more = rep.conflicts.count > 5 ? "; … \(rep.conflicts.count - 5) more" : ""
            throw LienzoError(.conflict,
                              "nothing undone: all \(rep.conflicts.count) entit\(rep.conflicts.count == 1 ? "y" : "ies") of batch \(rep.undoneBatchId) changed after it (\(details.joined(separator: "; "))\(more))",
                              hint: "the batch is still \(rep.status.rawValue); undo the later batches first (see `lienzo activity`) or edit the cards directly")
        }
        return try undoOutput(r, verb: "Undid")
    }

    func discard(_ ref: String) throws -> Output {
        let batch = try store.resolveBatch(ref)
        let r = try write { w in try w.discardBatch(batch.id) }
        return try undoOutput(r, verb: "Discarded")
    }

    func accept(_ ref: String) throws -> Output {
        let batch = try store.resolveBatch(ref)
        do {
            let r = try write { w in try w.acceptBatch(batch.id) }
            return Output(json: try .encode(r.value), text: "Accepted batch \(r.value.id) (now \(r.value.status.rawValue))")
        } catch var e as LienzoError where e.code == .readonly {
            if e.hint == nil {
                e.hint = "ask the user to accept it in the Lienzo app (activity panel); agents may discard their own pending batches"
            }
            throw e
        }
    }
}
