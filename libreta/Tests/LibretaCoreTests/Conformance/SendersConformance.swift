import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Scenario steps of docs/SPEC.md «Core additions for Lecturas», A11–A13 (conformance/README.md "Senders"):
/// `exportPages` (`notebook`, `pages`, optional `append {notebookKey, title, source, items [{page, key}]}`; `as`
/// keeps the bytes as an archive label) → the summarized archive, whether its bytes are canonical and whether they
/// equal `exportNotebook`'s; `importNotebook` (`archive` label, `file`, `text` or `json`; `folder`; `idPolicy`
/// fresh | preserve | keepWhenFree; `as`) → the import result with its `idMap` (`[[old, new], …]` in archive order);
/// `appendPages` (same sources, `into`, `idPolicy`) → `idMap`; `purgePages` / `purgeNotebook`; `createNotebookWithId` (`id`, `title`, `cover`, `paper`,
/// `firstPageId`, `as`); `openLog` (`notebook`, `session`, `scope` full | elementsOnly) starts the session that later
/// steps naming it use.
extension ScenarioRun {
    func runSenders(_ s: JSONValue) throws -> JSONValue? {
        switch s["do"]?.stringValue ?? "" {
        case "exportPages":
            let nb = try ref(s["notebook"])
            let append = try s["append"].map { a in
                ArchiveAppend(notebookKey: a["notebookKey"]?.stringValue ?? "", title: a["title"]?.stringValue ?? "",
                              source: a["source"]?.stringValue ?? "",
                              items: try (a["items"]?.arrayValue ?? []).map { ArchiveAppend.Item(pageId: try ref($0["page"]), key: $0["key"]?.stringValue ?? "") })
            }
            let data = try store.exportPages(notebookId: nb, pageIds: try refs(s["pages"]), append: append)
            if let l = s["as"]?.stringValue { archives[l] = data }
            let json = try JSONValue.parse(data)
            return .object(["archive": summarize(json), "canonical": .bool(CanonicalJSON.data(json) == data),
                            "sameAsExportNotebook": .bool(data == (try store.exportNotebook(nb)))])
        case "importNotebook":
            let data = try sendersData(s)
            let r = try store.importNotebook(data, folderId: try optRef(s["folder"]), idPolicy: try idPolicy(s))
            label(s, r.notebook.id)
            return .object(["notebook": r.notebook.json, "pageCount": .int(r.pageCount), "elementCount": .int(r.elementCount),
                            "assetCount": .int(r.assetCount), "idMap": try idMap(r.idMap, archive: data)])
        case "appendPages":
            let data = try sendersData(s)
            let map = try store.appendPages(fromArchive: data, into: try ref(s["into"]), idPolicy: try idPolicy(s))
            return .object(["idMap": try idMap(map, archive: data)])
        case "purgePages":
            try store.purgePages(try refs(s["pages"]))
            return .null
        case "purgeNotebook":
            try store.purgeNotebook(try ref(s["notebook"]))
            return .null
        case "createNotebookWithId":
            let (n, p) = try store.createNotebook(id: s["id"]?.stringValue ?? "", title: s["title"]?.stringValue ?? "",
                                                  cover: s["cover"].map { try CoverSpec(json: $0) } ?? .default,
                                                  paper: s["paper"].map { try PaperSpec(json: $0) } ?? .default,
                                                  firstPageId: s["firstPageId"]?.stringValue)
            label(s, n.id)
            return .object(["notebook": n.json, "firstPage": p.json])
        case "openLog":
            let nb = try ref(s["notebook"])
            let session = s["session"]?.stringValue ?? "s"
            guard let scope = OperationLog.Scope(rawValue: s["scope"]?.stringValue ?? "full") else {
                throw LibretaError(.invalid, "conformance: bad scope")
            }
            let log = try OperationLog(store: store, notebookId: nb, sessionId: session, scope: scope)
            logs[nb + "/" + session] = log
            return .object(["scope": .string(log.scope.rawValue)])
        default:
            return nil
        }
    }

    /// `[[old, new], …]` in the archive's order (notebook, pages, elements): an object keyed by generated ids would
    /// name them in an order that changes from run to run.
    private func idMap(_ map: [String: String], archive: Data) throws -> JSONValue {
        let a = try JSONValue.parse(archive)
        let order = [a["notebook"]?["id"]?.stringValue].compactMap { $0 }
            + (a["pages"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
            + (a["elements"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }
        return .array(order.compactMap { old in map[old].map { .array([.string(old), .string($0)]) } })
    }

    private func idPolicy(_ s: JSONValue) throws -> ArchiveIdPolicy {
        guard let p = ArchiveIdPolicy(rawValue: s["idPolicy"]?.stringValue ?? "fresh") else {
            throw LibretaError(.invalid, "conformance: bad idPolicy")
        }
        return p
    }

    private func sendersData(_ s: JSONValue) throws -> Data {
        if let a = s["archive"]?.stringValue, let d = archives[a] { return d }
        if let f = s["file"]?.stringValue { return try Data(contentsOf: root.appendingPathComponent(f)) }
        if let t = s["text"]?.stringValue { return Data(t.utf8) }
        if let j = s["json"] { return CanonicalJSON.data(j) }
        throw LibretaError(.invalid, "conformance: the step needs archive, file, text or json")
    }
}
