import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Scenario steps of docs/SPEC.md «Receiving notes from Lecturas» (conformance/README.md "Receiving"):
/// `receiveArchive` and `openArchive` (`archive` label, `file`, `text` or `json`; `folder`; `as` labels the notebook)
/// and `links` (`notebook_links` by key, `received_items` in the order received).
extension ScenarioRun {
    func runReceive(_ s: JSONValue) throws -> JSONValue? {
        switch s["do"]?.stringValue ?? "" {
        case "receiveArchive":
            let r = try store.receiveArchive(try archiveData(s), folderId: try optRef(s["folder"]))
            label(s, r.notebook.id)
            return r.json
        case "openArchive":
            switch try store.openArchive(try archiveData(s), folderId: try optRef(s["folder"])) {
            case .imported(let r):
                label(s, r.notebook.id)
                return .object(["imported": .object(["notebook": r.notebook.json, "pageCount": .int(r.pageCount),
                                                     "elementCount": .int(r.elementCount), "assetCount": .int(r.assetCount)])])
            case .received(let r):
                label(s, r.notebook.id)
                return .object(["received": r.json])
            }
        case "links":
            return .object([
                "links": .array(try store.notebookLinks().map(\.json)),
                "items": .array(try store.receivedItems().map { i in
                    .object(["notebookId": .string(i.notebookId), "key": .string(i.key), "pageId": i.pageId.map(JSONValue.string) ?? .null])
                }),
            ])
        default:
            return nil
        }
    }

    private func archiveData(_ s: JSONValue) throws -> Data {
        if let a = s["archive"]?.stringValue, let d = archives[a] { return d }
        if let f = s["file"]?.stringValue { return try Data(contentsOf: root.appendingPathComponent(f)) }
        if let t = s["text"]?.stringValue { return Data(t.utf8) }
        if let j = s["json"] { return CanonicalJSON.data(j) }
        throw LibretaError(.invalid, "conformance: the step needs archive, file, text or json")
    }
}
