import Foundation
import LienzoCore

/// Human-readable renderings of core read models.
enum Render {
    static func node(_ n: GraphNode) -> String {
        let kind = n.entity == .board ? "board" : (n.kind?.rawValue ?? "item")
        let location = n.entity == .board ? n.path : "\(n.path)"
        return "[\(kind)] \(Text.line(n.title, max: 60)) \(Text.id(n.id)) · \(location)"
    }

    static func neighbor(_ h: NeighborHit) -> String {
        let arrow = h.direction == .out ? "→" : "←"
        var s = "d\(h.depth) \(arrow)\(h.via.rawValue)  \(node(h.node))"
        if let l = h.label, !l.isEmpty { s += "  \(Text.quote(l))" }
        return s
    }

    static func backlink(_ b: Backlink) -> String {
        var s = "\(b.kind.rawValue)  \(b.sourceBoardPath) › \(Text.line(b.sourceTitle, max: 50))"
        if let i = b.sourceItemId { s += " \(Text.id(i))" }
        if let t = b.targetItemId { s += " → card \(Text.id(t))" }
        if let snip = b.snippet, !snip.isEmpty { s += " — \(Text.line(snip, max: 80))" }
        return s
    }

    static func path(_ steps: [PathStep]) -> String {
        var lines: [String] = []
        for (i, step) in steps.enumerated() {
            if let via = step.via {
                let arrow = step.direction == .in ? "←" : "→"
                var edge = "   \(arrow) \(via.rawValue)"
                if let l = step.label, !l.isEmpty { edge += " \(Text.quote(l))" }
                lines.append(edge)
            }
            lines.append("\(i + 1). \(node(step.node))")
        }
        lines.append("(\(max(0, steps.count - 1)) hop\(steps.count == 2 ? "" : "s"))")
        return lines.joined(separator: "\n")
    }

    static func tree(_ n: TreeNode, prefix: String, isLast: Bool, isRoot: Bool, into lines: inout [String]) {
        let branch = isRoot ? "" : (isLast ? "└── " : "├── ")
        var label = "\(isRoot ? n.path : n.title) \(Text.id(n.id)) · \(n.itemCount) card\(n.itemCount == 1 ? "" : "s")"
        if n.permission != .free { label += " · \(n.permission.rawValue)" }
        lines.append(prefix + branch + label)
        let childPrefix = isRoot ? prefix : prefix + (isLast ? "    " : "│   ")
        let total = n.children.count + n.refs.count + (n.truncated ? 1 : 0)
        var index = 0
        for c in n.children {
            index += 1
            tree(c, prefix: childPrefix, isLast: index == total, isRoot: false, into: &lines)
        }
        for r in n.refs {
            index += 1
            lines.append(childPrefix + (index == total ? "└── " : "├── ") + "↗ \(r.title) → \(r.targetPath) \(Text.id(r.itemId))")
        }
        if n.truncated {
            lines.append(childPrefix + "└── … (deeper boards hidden; raise --depth)")
        }
    }

    static func batchLine(_ b: Batch) -> String {
        var s = "\(b.id)  \(Text.pad(b.status.rawValue, 9)) \(b.actor)  \(Text.date(b.createdAt))"
        if let i = b.intent, !i.isEmpty { s += "  \(Text.quote(Text.line(i, max: 60)))" }
        if let u = b.undoOf { s += "  (undo of \(u))" }
        return s
    }

    static func item(_ it: Item, title: String) -> String {
        "[\(it.kind.rawValue)] \(Text.line(title, max: 60)) \(Text.id(it.id)) at \(Text.position(it.x, it.y))"
    }

    static func detail(_ d: ItemDetail, service: LienzoService) -> String {
        let it = d.item
        var lines = ["# \(d.title)"]
        var meta = "\(Text.id(it.id)) · \(it.kind.rawValue) · \(d.boardPath)"
        if let ct = d.columnTitle { meta += " · in column \(Text.quote(ct))" }
        lines.append(meta)
        lines.append(d.deepLink)
        var geo = "position \(Text.position(it.x, it.y)) · width \(Text.number(it.w))"
        if let h = it.h { geo += " · height \(Text.number(h))" }
        if let e = it.element, e.look != nil { geo += " · element \(e.id)" }
        if let size = it.content.fontSize { geo += " · font size \(Text.number(size))" }
        if let c = it.color { geo += " · color \(c.rawValue)" }
        geo += " · v\(it.version) by \(it.updatedBy)"
        lines.append(geo)
        lines.append("")
        let c = it.content
        switch it.kind {
        case .note:
            lines.append(c.text ?? "")
            if let issues = d.wikiIssues, !issues.isEmpty {
                lines.append("")
                for issue in issues { lines.append(LienzoStore.wikiIssueLine(issue)) }
            }
        case .link, .video:
            if let u = c.url { lines.append("url: \(u)") }
            if let t = c.title { lines.append("title: \(t)") }
            if let s = c.siteName { lines.append("site: \(s)") }
            if let s = c.summary { lines.append("summary: \(s)") }
            if let v = c.videoId { lines.append("videoId: \(v)") }
            if let ch = c.channel { lines.append("channel: \(ch)") }
            if let t = c.contentType { lines.append("type: \(t)") }
            if let u = c.imageURL { lines.append("image: \(u)") }
            for (label, id) in [("preview", c.imageAssetId), ("icon", c.iconAssetId)] {
                guard let id else { continue }
                if let a = try? service.store.asset(id) {
                    var s = "\(label): \(a.mime)"
                    if let w = a.width, let h = a.height { s += " · \(w)×\(h)" }
                    lines.append(s + " · \(service.store.assetURL(a.id).path)")
                } else {
                    lines.append("\(label): \(id) (missing)")
                }
            }
        case .image:
            if let a = d.asset {
                var s = "image: \(a.mime) · \(a.size) bytes"
                if let w = a.width, let h = a.height { s += " · \(w)×\(h)" }
                if let n = a.originalName { s += " · \(n)" }
                lines.append(s)
                lines.append("asset: \(service.store.assetURL(a.id).path)")
            } else if let id = c.assetId {
                lines.append("asset: \(id) (missing)")
            }
        case .board:
            if let b = c.linkedBoardId { lines.append("sub-board: \(service.boardPath(b)) \(Text.id(b))") }
        case .ref:
            if let b = c.linkedBoardId {
                lines.append("↗ reference to \(service.boardPath(b)) \(Text.id(b))" + (c.linkedItemId.map { " card \(Text.id($0))" } ?? "")
                             + (((try? service.store.refTargetDeleted(it)) ?? false) ? " (deleted)" : ""))
            }
        case .column:
            if let t = c.title { lines.append("column: \(t)") }
        }
        if !d.neighbors.isEmpty {
            lines.append("")
            lines.append("Neighbors:")
            for n in d.neighbors { lines.append("  " + neighbor(n)) }
        }
        return lines.joined(separator: "\n")
    }
}
