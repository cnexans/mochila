import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// One scenario (conformance/README.md "Scenarios"): a fresh library, steps run in order, each step's output (or
/// its error) recorded. Generated ids are named afterwards (`normalize`).
final class ScenarioRun {
    let store: LibretaStore
    let root: URL
    let clock = ManualClock()
    /// label → id
    var labels: [String: String] = [:]
    var archives: [String: Data] = [:]
    var logs: [String: OperationLog] = [:]

    init(home: URL, root: URL) throws {
        self.root = root
        store = try LibretaStore(home: home, clock: clock.clock)
    }

    // MARK: References

    /// `@label` → id; `@label/N` → the Nth live page of notebook `label`; anything else verbatim.
    func ref(_ v: JSONValue?) throws -> String {
        guard let s = v?.stringValue else { throw LibretaError(.invalid, "conformance: missing reference") }
        guard s.hasPrefix("@") else { return s }
        let body = s.dropFirst()
        if let slash = body.firstIndex(of: "/") {
            let nb = try ref(.string("@" + body[..<slash]))
            guard let n = Int(body[body.index(after: slash)...]), let p = try store.page(notebookId: nb, number: n) else {
                throw LibretaError(.notFound, "conformance: no page \(s)")
            }
            return p.id
        }
        guard let id = labels[String(body)] else { throw LibretaError(.invalid, "conformance: unknown label \(s)") }
        return id
    }

    func refs(_ v: JSONValue?) throws -> [String] { try (v?.arrayValue ?? []).map { try ref($0) } }

    func optRef(_ v: JSONValue?) throws -> String? {
        guard let v, !v.isNull else { return nil }
        return try ref(v)
    }

    func label(_ step: JSONValue, _ id: String) {
        if let l = step["as"]?.stringValue { labels[l] = id }
    }

    func position(_ v: JSONValue?) throws -> PagePosition {
        guard let v, !v.isNull else { return .end }
        if v.stringValue == "start" { return .start }
        if v.stringValue == "end" { return .end }
        if let a = v["after"] { return .after(try ref(a)) }
        if let b = v["before"] { return .before(try ref(b)) }
        throw LibretaError(.invalid, "conformance: bad position")
    }

    func change(_ c: JSONValue?) -> PaperChange {
        func e<E: RawRepresentable>(_ k: String, _ t: E.Type) -> E? where E.RawValue == String {
            c?[k]?.stringValue.flatMap(E.init(rawValue:))
        }
        return PaperChange(template: e("template", PaperTemplate.self), color: e("color", PaperColor.self),
                           size: e("size", PaperSize.self), orientation: e("orientation", PaperOrientation.self),
                           margin: c?["margin"]?.boolValue)
    }

    /// Runs `body` directly, or through the operation log of `session` when the step names one.
    func maybeLogged<T>(_ step: JSONValue, notebook: () throws -> String, kind: OperationKind, _ body: () throws -> T) throws -> (T, JSONValue?) {
        guard let session = step["session"]?.stringValue else { return (try body(), nil) }
        let nb = try notebook()
        let key = nb + "/" + session
        if logs[key] == nil { logs[key] = try OperationLog(store: store, notebookId: nb, sessionId: session) }
        let (v, rec) = try logs[key]!.perform(kind, body)
        return (v, rec.map { $0.json() })
    }

    func log(_ step: JSONValue) throws -> OperationLog {
        let nb = try ref(step["notebook"])
        let session = step["session"]?.stringValue ?? "s"
        let key = nb + "/" + session
        if logs[key] == nil { logs[key] = try OperationLog(store: store, notebookId: nb, sessionId: session) }
        return logs[key]!
    }

    func notebookOf(page: String) throws -> String { try store.requirePage(page).notebookId }

    // MARK: Steps

    func step(_ step: JSONValue) -> JSONValue {
        clock.advance(ms: 1000)
        do { return try run(step) } catch let e as LibretaError {
            return ConformanceTests.errorJSON(e)
        } catch {
            return ConformanceTests.errorJSON(LibretaError.wrap(error))
        }
    }

    func run(_ s: JSONValue) throws -> JSONValue {
        let d = s["do"]?.stringValue ?? ""
        switch d {
        // Folders
        case "createFolder":
            let f = try store.createFolder(title: s["title"]?.stringValue ?? "", parentId: try optRef(s["parent"]))
            label(s, f.id)
            return f.json
        case "renameFolder": return try store.renameFolder(try ref(s["folder"]), title: s["title"]?.stringValue ?? "").json
        case "moveFolder": return try store.moveFolder(try ref(s["folder"]), to: try optRef(s["parent"])).json
        case "trashFolder": try store.trashFolder(try ref(s["folder"])); return .null
        case "restoreFolder": try store.restoreFolder(try ref(s["folder"])); return .null
        case "deleteFolderForever": try store.deleteFolderForever(try ref(s["folder"])); return .null
        case "folders": return .array(try store.folders(parentId: try optRef(s["parent"])).map(\.json))

        // Notebooks
        case "createNotebook":
            let n = try store.createNotebook(title: s["title"]?.stringValue ?? "", folderId: try optRef(s["folder"]),
                                             cover: s["cover"].map { try CoverSpec(json: $0) } ?? .default,
                                             paper: s["paper"].map { try PaperSpec(json: $0) } ?? .default)
            label(s, n.id)
            return n.json
        case "renameNotebook": return try store.renameNotebook(try ref(s["notebook"]), title: s["title"]?.stringValue ?? "").json
        case "moveNotebook": return try store.moveNotebook(try ref(s["notebook"]), to: try optRef(s["folder"])).json
        case "setFavorite": return try store.setFavorite(try ref(s["notebook"]), s["value"]?.boolValue ?? true).json
        case "setCover": return try store.setCover(try ref(s["notebook"]), cover: try CoverSpec(json: s["cover"])).json
        case "setDefaultPaper": return try store.setDefaultPaper(try ref(s["notebook"]), paper: try PaperSpec(json: s["paper"])).json
        case "duplicateNotebook":
            let n = try store.duplicateNotebook(try ref(s["notebook"]))
            label(s, n.id)
            return n.json
        case "trashNotebook": try store.trashNotebook(try ref(s["notebook"])); return .null
        case "restoreNotebook": try store.restoreNotebook(try ref(s["notebook"])); return .null
        case "deleteNotebookForever": try store.deleteNotebookForever(try ref(s["notebook"])); return .null
        case "markOpened": try store.markOpened(try ref(s["notebook"]), pageId: try optRef(s["page"])); return try store.requireNotebook(try ref(s["notebook"])).json
        case "notebooks":
            let filter: NotebookFilter
            switch s["filter"]?.stringValue ?? "all" {
            case "favorites": filter = .favorites
            case "recent": filter = .recent(limit: s["limit"]?.intValue ?? 20)
            case "trash": filter = .trash
            case "folder": filter = .folder(try optRef(s["folder"]))
            default: filter = .all
            }
            let sort = NotebookSort(rawValue: s["sort"]?.stringValue ?? "modified") ?? .modified
            return .array(try store.notebooks(filter, sort: sort).map { x in
                .object(["id": .string(x.notebook.id), "title": .string(x.notebook.title), "pageCount": .int(x.pageCount),
                         "firstPage": x.firstPage.map { .string($0.id) } ?? .null])
            })
        case "notebook": return try store.requireNotebook(try ref(s["notebook"])).json

        // Pages
        case "addPage":
            let nb = try ref(s["notebook"])
            let paper = try s["paper"].map { try PaperSpec(json: $0) }
            let pos = try position(s["position"])
            let (p, rec) = try maybeLogged(s, notebook: { nb }, kind: .addPage) { try store.addPage(notebookId: nb, at: pos, paper: paper) }
            label(s, p.id)
            return .object(["page": p.json, "op": rec ?? .null])
        case "insertPages":
            let nb = try ref(s["notebook"])
            let specs = try (s["pages"]?.arrayValue ?? []).map { (try PaperSpec(json: $0["paper"]), try PageBackground(json: $0["background"])) }
            return .array(try store.insertPages(notebookId: nb, at: try position(s["position"]), specs: specs).map(\.json))
        case "duplicatePage":
            let pid = try ref(s["page"])
            let (p, rec) = try maybeLogged(s, notebook: { try notebookOf(page: pid) }, kind: .duplicatePage) { try store.duplicatePage(pid) }
            label(s, p.id)
            return .object(["page": p.json, "op": rec ?? .null])
        case "deletePages":
            let ids = try refs(s["pages"])
            let (_, rec) = try maybeLogged(s, notebook: { try notebookOf(page: ids.first ?? "") }, kind: .deletePage) { try store.deletePages(ids) }
            return .object(["op": rec ?? .null])
        case "restorePages": try store.restorePages(try refs(s["pages"])); return .null
        case "deletePagesForever": try store.deletePagesForever(try refs(s["pages"])); return .null
        case "movePages":
            let ids = try refs(s["pages"])
            let pos = try position(s["position"])
            let (_, rec) = try maybeLogged(s, notebook: { try notebookOf(page: ids.first ?? "") }, kind: .movePage) { try store.movePages(ids, to: pos) }
            return .object(["op": rec ?? .null])
        case "setBookmarked":
            let pid = try ref(s["page"])
            let (_, rec) = try maybeLogged(s, notebook: { try notebookOf(page: pid) }, kind: .bookmark) {
                try store.setBookmarked(pid, s["value"]?.boolValue ?? true)
            }
            return .object(["op": rec ?? .null])
        case "setPaper":
            let ids = try refs(s["pages"])
            let (_, rec) = try maybeLogged(s, notebook: { try notebookOf(page: ids.first ?? "") }, kind: .paper) {
                try store.setPaper(change(s["change"]), pageIds: ids)
            }
            return .object(["op": rec ?? .null])
        case "setPaperAll":
            let nb = try ref(s["notebook"])
            let (_, rec) = try maybeLogged(s, notebook: { nb }, kind: .paper) { try store.setPaperForAllPages(change(s["change"]), notebookId: nb) }
            return .object(["op": rec ?? .null])
        case "setPageText": try store.setPageText(try ref(s["page"]), text: s["text"]?.stringValue ?? ""); return .null
        case "pages":
            return .array(try store.pages(notebookId: try ref(s["notebook"]), includeDeleted: s["includeDeleted"]?.boolValue ?? false).map(\.json))

        // Elements
        case "addElements":
            let pid = try ref(s["page"])
            let contents = try (s["elements"]?.arrayValue ?? []).map(content)
            let (els, rec) = try maybeLogged(s, notebook: { try notebookOf(page: pid) }, kind: .add) { try store.addElements(contents, pageId: pid) }
            if let names = s["as"]?.arrayValue { for (n, e) in zip(names, els) { if let n = n.stringValue { labels[n] = e.id } } }
            return .object(["elements": .array(els.map(elementJSON)), "op": rec ?? .null])
        case "updateElement":
            var e = try store.requireElement(try ref(s["element"]))
            if let c = s["content"] { e.content = try content(c) }
            if let p = s["page"] { e.pageId = try ref(p) }
            if let z = s["zKey"]?.stringValue { e.zKey = z }
            let target = e
            let (els, rec) = try maybeLogged(s, notebook: { try notebookOf(page: target.pageId) }, kind: .transform) { try store.updateElements([target]) }
            return .object(["elements": .array(els.map(elementJSON)), "op": rec ?? .null])
        case "removeElements":
            let ids = try refs(s["elements"])
            let nbHint = try ids.first.map { try store.requireElement($0).pageId }
            let (_, rec) = try maybeLogged(s, notebook: { try notebookOf(page: nbHint ?? "") }, kind: .remove) { try store.removeElements(ids) }
            return .object(["op": rec ?? .null])
        case "replaceElements":
            let ids = try refs(s["elements"])
            let pid = try ref(s["page"])
            let contents = try (s["with"]?.arrayValue ?? []).map(content)
            let (els, rec) = try maybeLogged(s, notebook: { try notebookOf(page: pid) }, kind: .erase) { try store.replaceElements(ids, with: contents, pageId: pid) }
            return .object(["elements": .array(els.map(elementJSON)), "op": rec ?? .null])
        case "bringToFront": try store.bringToFront(try refs(s["elements"])); return .null
        // «Escritura a texto» (one operation each, through the session's log)
        case "replaceInkWithText":
            let e = try log(s).replaceInkWithText(try refs(s["strokes"]), text: try TextData(json: s["data"]),
                                                  pageId: try ref(s["page"]), keepInk: s["keepInk"]?.boolValue ?? false)
            label(s, e.id)
            return .object(["element": elementJSON(e)])
        case "insertHandwriting":
            var e = try store.requireElement(try ref(s["element"]))
            if case .text(var data) = e.content {
                data.markdown = HandwritingLayout.inserting(s["text"]?.stringValue ?? "", into: data.markdown, mode: data.mode,
                                                            at: s["index"]?.intValue)
                e.content = .text(data)
            }
            return .object(["element": elementJSON(try log(s).insertHandwriting(try refs(s["strokes"]), into: e))])
        case "elements": return .array(try store.elements(pageId: try ref(s["page"])).map(elementJSON))
        case "elementsIn":
            let r = try JSONReader(s["rect"], "rect")
            let rect = Rect(x: try r.double("x"), y: try r.double("y"), w: try r.double("w"), h: try r.double("h"))
            return .array(try store.elements(pageId: try ref(s["page"]), intersecting: rect).map { .string($0.id) })

        // Undo
        case "undo": return try log(s).undo().json()
        case "redo": return try log(s).redo().json()
        case "undoLog":
            return .array(try OperationLog.entries(store: store, notebookId: try ref(s["notebook"]), sessionId: s["session"]?.stringValue)
                .map { $0.json(includeChanges: s["changes"]?.boolValue ?? false) })

        // Assets
        case "importImage":
            let a = try store.importImage(data: try Data(contentsOf: root.appendingPathComponent(try ref(s["file"]))))
            label(s, a.id)
            return a.json
        case "storeFile":
            let data = try Data(contentsOf: root.appendingPathComponent(try ref(s["file"])))
            let mime = AssetInspector.mimeType(of: data)
            let a = try store.storeAsset(data: data, mime: mime, pageCount: mime == "application/pdf" ? AssetInspector.pdfPageCount(of: data) : nil)
            label(s, a.id)
            return a.json
        case "assets":
            return .array(try store.db.query("SELECT \(assetColumns) FROM assets ORDER BY id").map { Asset(row: $0).json })

        // Search / trash / maintenance
        case "search": return .array(try store.search(s["query"]?.stringValue ?? "", limit: s["limit"]?.intValue ?? 50).map(\.json))
        case "trash":
            let t = try store.trash()
            return .object(["folders": .array(t.folders.map { .string($0.id) }), "notebooks": .array(t.notebooks.map { .string($0.id) }),
                            "pages": .array(t.pages.map { .string($0.id) })])
        case "advanceDays": clock.advance(days: Int64(s["days"]?.intValue ?? 0)); return .null
        case "maintenance":
            let r = try store.runMaintenance()
            return .object(["purgedFolders": .int(r.purgedFolders), "purgedNotebooks": .int(r.purgedNotebooks),
                            "purgedPages": .int(r.purgedPages), "prunedOperations": .int(r.prunedOperations),
                            "deletedAssets": .int(r.deletedAssets)])

        // Exchange
        case "exportNotebook":
            let data = try store.exportNotebook(try ref(s["notebook"]))
            if let l = s["as"]?.stringValue { archives[l] = data }
            return summarize(try JSONValue.parse(data))
        case "exportBytes":
            let data = try store.exportNotebook(try ref(s["notebook"]))
            let expected = try Data(contentsOf: root.appendingPathComponent(s["file"]?.stringValue ?? ""))
            return .object(["equal": .bool(data == expected), "size": .int(data.count)])
        case "importArchive":
            let data: Data
            if let a = s["archive"]?.stringValue, let d = archives[a] { data = d }
            else if let f = s["file"]?.stringValue { data = try Data(contentsOf: root.appendingPathComponent(f)) }
            else if let t = s["text"]?.stringValue { data = Data(t.utf8) }
            else if let j = s["json"] { data = CanonicalJSON.data(j) }
            else { throw LibretaError(.invalid, "conformance: importArchive needs archive, file, text or json") }
            let r = try store.importNotebook(data, folderId: try optRef(s["folder"]), preservingIds: s["preservingIds"]?.boolValue ?? false)
            label(s, r.notebook.id)
            return .object(["notebook": r.notebook.json, "pageCount": .int(r.pageCount), "elementCount": .int(r.elementCount),
                            "assetCount": .int(r.assetCount)])
        default:
            // Receiving from other apps (ReceiveConformance.swift).
            if let v = try runReceive(s) { return v }
            // Sending apps and permanent deletion (SendersConformance.swift).
            if let v = try runSenders(s) { return v }
            throw LibretaError(.invalid, "conformance: unknown step \(d)")
        }
    }

    /// Element content from a step: `{kind:"stroke", style, points}`, `{kind:"text", data}`, `{kind:"image", data}`.
    func content(_ v: JSONValue) throws -> ElementContent {
        switch v["kind"]?.stringValue {
        case "stroke":
            return try .stroke(try StrokeStyle(json: v["style"]), points: try StoragePure.points(v["points"]))
        case "text":
            return .text(try TextData(json: v["data"]))
        case "image":
            var d = v["data"]?.objectValue ?? [:]
            if let a = d["assetId"]?.stringValue, a.hasPrefix("@") { d["assetId"] = .string(try ref(.string(a))) }
            return .image(try ImageData(json: .object(d)))
        default:
            throw LibretaError(.invalid, "conformance: bad element kind")
        }
    }

    func elementJSON(_ e: Element) -> JSONValue {
        var o = e.json.objectValue ?? [:]
        o["bounds"] = e.bounds.json
        return .object(o)
    }

    /// Archive JSON with asset bytes replaced by their size.
    func summarize(_ archive: JSONValue) -> JSONValue {
        guard var o = archive.objectValue else { return archive }
        o["assets"] = .array((o["assets"]?.arrayValue ?? []).map { a in
            var x = a.objectValue ?? [:]
            if let d = x["data"]?.stringValue { x["data"] = .string("<\(Data(base64Encoded: d)?.count ?? -1) bytes>") }
            return .object(x)
        })
        return .object(o)
    }

    // MARK: Normalization

    static let timestampKeys: Set<String> = ["createdAt", "updatedAt", "openedAt", "deletedAt"]

    /// Timestamps → "@t" (null stays null); ids → "@label" or "@id1", "@id2"… by first appearance (keys in canonical
    /// order); `seq` / `targetSeq` kept (they are deterministic per library).
    func normalize(_ v: JSONValue) -> JSONValue {
        var names: [String: String] = [:]
        for (l, id) in labels { names[id] = "@" + l }
        var counter = 0
        func name(_ s: String) -> String {
            guard IDGenerator.isID(s) else { return s }
            if let n = names[s] { return n }
            counter += 1
            names[s] = "@id\(counter)"
            return names[s]!
        }
        func walk(_ v: JSONValue) -> JSONValue {
            switch v {
            case .string(let s): return .string(name(s))
            case .array(let a): return .array(a.map(walk))
            case .object(let o):
                var out: [String: JSONValue] = [:]
                for k in CanonicalJSON.sortedKeys(o) {
                    let val = o[k]!
                    if Self.timestampKeys.contains(k), case .number = val { out[name(k)] = .string("@t"); continue }
                    out[name(k)] = walk(val)
                }
                return .object(out)
            default: return v
            }
        }
        return walk(v)
    }
}
