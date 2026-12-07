import CryptoKit
import Foundation
import LienzoCore

/// Id-independent description of a `.lienzo` archive, to check that an archive imports
/// "identically" (CA16): every import assigns new ids, so boards are named by their path, cards by
/// board path + kind + position, and ids inside card contents (board targets, column membership,
/// deep links) are replaced by those names. Asset bytes are compared by SHA-256.
///
/// With `authorship`, entities last changed by an agent carry ` by=<agent>` (CA16: an agent's cards
/// stay the agent's across Mac → iPad → Mac). Entities written by the user or by the importing actor
/// are not distinguished: every import stamps the importing actor, which differs between the app
/// (`user`) and a CLI import.
enum ArchiveCanonical {
    static func lines(_ archive: LienzoArchive, authorship: Bool = true) -> [String] {
        func by(_ actor: String) -> String { authorship && Actor.isAgent(actor) ? " by=\(actor)" : "" }
        let boards = archive.boards.filter { !$0.deleted }
        let byId = Dictionary(uniqueKeysWithValues: boards.map { ($0.id, $0) })
        func path(_ id: String) -> String {
            var parts: [String] = []
            var current = byId[id]
            var guardCount = 0
            while let board = current, guardCount < 64 {
                parts.insert(board.title, at: 0)
                current = board.id == archive.root ? nil : board.parentId.flatMap { byId[$0] }
                guardCount += 1
            }
            return parts.joined(separator: "/")
        }
        var names: [String: String] = [:]
        for board in boards { names[board.id] = "<board \(path(board.id))>" }
        let items = archive.items.filter { !$0.deleted }
        for item in items {
            names[item.id] = "<\(item.kind.rawValue) \(path(item.boardId)) @\(Int(item.x)),\(Int(item.y))>"
        }
        func rename(_ text: String) -> String {
            var result = text
            for (id, name) in names.sorted(by: { $0.key.count > $1.key.count }) {
                result = result.replacingOccurrences(of: id, with: name)
            }
            return result
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        var lines: [String] = []
        for board in boards {
            let parent = board.id == archive.root ? "-" : (board.parentId.flatMap { names[$0] } ?? "-")
            lines.append("board \(path(board.id)) parent=\(parent) permission=\(board.permission.rawValue)" + by(board.updatedBy))
        }
        for item in items {
            let content = (try? encoder.encode(item.content)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
            let parent = item.parentItemId.flatMap { names[$0] } ?? "-"
            let h = item.h.map { String(Int($0)) } ?? "auto"
            lines.append("item \(names[item.id]!) w=\(Int(item.w)) h=\(h) color=\(item.color?.rawValue ?? "-") "
                         + "in=\(parent) content=\(rename(content))" + by(item.updatedBy))
        }
        for c in archive.connections where !c.deleted {
            let from = names[c.fromId] ?? c.fromId, to = names[c.toId] ?? c.toId
            lines.append("connection \(from) -> \(to) label=\(c.label ?? "-") color=\(c.color?.rawValue ?? "-") "
                         + "style=\(c.style?.rawValue ?? "-")" + by(c.updatedBy))
        }
        for asset in archive.assets {
            let digest = asset.data.flatMap { Data(base64Encoded: $0) }.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
            lines.append("asset \(asset.id) \(asset.mime) \(asset.width ?? 0)x\(asset.height ?? 0) sha256=\(digest ?? "none")")
        }
        return lines.sorted()
    }

    /// Readable difference for failure messages.
    static func diff(_ expected: [String], _ actual: [String]) -> String {
        let e = Set(expected), a = Set(actual)
        let missing = expected.filter { !a.contains($0) }.map { "- \($0)" }
        let extra = actual.filter { !e.contains($0) }.map { "+ \($0)" }
        return (missing + extra).joined(separator: "\n")
    }
}
