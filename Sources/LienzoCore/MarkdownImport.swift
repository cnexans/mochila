import Foundation

/// Markdown import modes.
public enum MarkdownImportMode: String, Codable, CaseIterable, Sendable {
    /// Each heading/bullet becomes a note; parent -> child connections; tree layout.
    case mindmap
    /// Each heading section (heading + body) becomes one note; grid layout.
    case notes
}

/// Outline parsed from markdown headings and bullets.
public struct OutlineNode: Hashable, Sendable {
    public var text: String
    /// Extra paragraph lines attached to the node.
    public var body: [String]
    public var isHeading: Bool
    public var children: [OutlineNode]

    /// Note text for the node (text + body paragraphs).
    public var noteText: String {
        body.isEmpty ? text : text + "\n\n" + body.joined(separator: "\n")
    }
}

/// Outcome of a markdown import.
public struct MarkdownImportResult: Codable, Hashable, Sendable {
    public var boardId: String
    /// True when the import created the board.
    public var createdBoard: Bool
    public var itemIds: [String]
    public var connectionIds: [String]
}

public enum MarkdownOutline {
    /// Text of the first `# ` heading, if any.
    public static func title(of markdown: String) -> String? {
        for line in MarkdownText.lines(markdown, omittingEmpty: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("# ") { return MarkdownText.strip(String(t.dropFirst(2))) }
        }
        return nil
    }

    private struct Flat { var text: String; var level: Int; var isHeading: Bool; var body: [String] }

    /// Parses headings (`#`..`######`) and bullets (`-`, `*`, `+`, `1.`; nesting by indentation) into
    /// a forest. Paragraph lines attach to the previous node; fenced code blocks are kept verbatim.
    public static func parse(_ markdown: String) -> [OutlineNode] {
        var flat: [Flat] = []
        var inFence = false
        var headingLevel = 0
        var preamble: [String] = []
        let bulletRe = try! NSRegularExpression(pattern: #"^([ \t]*)(?:[-*+]|\d+[.)])\s+(.*)$"#)
        for raw in MarkdownText.lines(markdown) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                attach(line, to: &flat, preamble: &preamble)
                continue
            }
            if inFence { attach(line, to: &flat, preamble: &preamble); continue }
            if trimmed.isEmpty { continue }
            if let m = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                let level = trimmed[m].filter { $0 == "#" }.count
                let text = String(trimmed[m.upperBound...]).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)
                headingLevel = level
                flat.append(Flat(text: text, level: level, isHeading: true, body: []))
                continue
            }
            let ns = line as NSString
            if let m = bulletRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let indent = ns.substring(with: m.range(at: 1)).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                var text = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("[ ] ") || text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { text = "- " + text }
                flat.append(Flat(text: text, level: 6 + headingLevel + 1 + indent / 2, isHeading: false, body: []))
                continue
            }
            attach(trimmed, to: &flat, preamble: &preamble)
        }
        if !preamble.isEmpty {
            // Text before the first heading/bullet is its own root and never takes children.
            flat.insert(Flat(text: preamble.joined(separator: "\n"), level: Int.max, isHeading: false, body: []), at: 0)
        }
        // Build the forest with a level stack. Bullets under heading level L get level 7+L+indent,
        // so they always nest under the current heading.
        var roots: [OutlineNode] = []
        var stack: [(level: Int, path: [Int])] = []
        func insert(_ node: OutlineNode, at path: [Int]) -> [Int] {
            if path.isEmpty { roots.append(node); return [roots.count - 1] }
            var newIndex = 0
            func go(_ nodes: inout [OutlineNode], _ p: ArraySlice<Int>) {
                if p.count == 1 {
                    nodes[p.first!].children.append(node)
                    newIndex = nodes[p.first!].children.count - 1
                } else {
                    go(&nodes[p.first!].children, p.dropFirst())
                }
            }
            go(&roots, path[...])
            return path + [newIndex]
        }
        for f in flat {
            while let top = stack.last, top.level >= f.level { stack.removeLast() }
            let node = OutlineNode(text: f.text, body: f.body, isHeading: f.isHeading, children: [])
            let path = insert(node, at: stack.last?.path ?? [])
            stack.append((f.level, path))
        }
        return roots
    }

    private static func attach(_ line: String, to flat: inout [Flat], preamble: inout [String]) {
        if flat.isEmpty { preamble.append(line) } else { flat[flat.count - 1].body.append(line) }
    }

    /// Splits markdown into note texts for `notes` mode: one per heading section (heading line kept),
    /// content before the first heading split by blank lines.
    public static func sections(_ markdown: String) -> [String] {
        var result: [String] = []
        var current: [String] = []
        var inFence = false
        var sawHeading = false
        func flush() {
            let text = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(text) }
            current.removeAll()
        }
        for raw in MarkdownText.lines(markdown) {
            let line = String(raw)
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) != nil {
                flush(); sawHeading = true
            } else if !inFence, !sawHeading, t.isEmpty {
                flush(); continue
            }
            current.append(line)
        }
        flush()
        return result
    }
}

extension Writer {
    /// Imports markdown into `boardId`, or into a new board (titled `title` ?? first `# ` heading ??
    /// "Importado") under `parentId` when `boardId` is nil. The imported block is placed at (0,0) on an
    /// empty board, otherwise below the existing content.
    @discardableResult
    public func importMarkdown(_ markdown: String, boardId: String?, title: String? = nil, parentId: String? = nil,
                               mode: MarkdownImportMode) throws -> MarkdownImportResult {
        var target: String
        var created = false
        if let boardId {
            target = try store.requireBoard(boardId).id
        } else {
            let t = Self.sanitizeTitle(title ?? MarkdownOutline.title(of: markdown) ?? "Importado")
            target = try createBoard(title: t, parentId: parentId).board.id
            created = true
        }
        let existing = Geometry.frames(of: try store.items(in: target)).map(\.value)
        let origin: (x: Double, y: Double) = Rect.boundingBox(existing).map { ($0.x, $0.maxY + 80) } ?? (0, 0)
        var itemIds: [String] = []
        var connectionIds: [String] = []
        // Lay out first (sizes are estimated from the text) so every card is created in place.
        struct Pending { var text: String; var color: ItemColor?; var parent: Int? }
        var pending: [Pending] = []
        switch mode {
        case .notes:
            pending = MarkdownOutline.sections(markdown).map { Pending(text: $0, color: nil, parent: nil) }
        case .mindmap:
            func walk(_ node: OutlineNode, parent: Int?, depth: Int) {
                pending.append(Pending(text: node.noteText, color: depth == 0 && node.isHeading ? .yellow : nil, parent: parent))
                let me = pending.count - 1
                for child in node.children { walk(child, parent: me, depth: depth + 1) }
            }
            for root in MarkdownOutline.parse(markdown) { walk(root, parent: nil, depth: 0) }
        }
        guard !pending.isEmpty else { throw LienzoError(.invalid, "nothing to import") }
        let nodes = pending.enumerated().map { idx, p -> LayoutEngine.Node in
            let probe = Item(boardId: target, kind: .note, content: ItemContent(text: p.text))
            return LayoutEngine.Node(id: String(idx), w: probe.w, h: probe.estimatedHeight)
        }
        let edges = pending.enumerated().compactMap { idx, p in p.parent.map { (String($0), String(idx)) } }
        let positions = mode == .mindmap ? LayoutEngine.tree(nodes, edges: edges) : LayoutEngine.grid(nodes)
        var createdIds: [String] = []
        for (idx, p) in pending.enumerated() {
            let pos = positions[String(idx)] ?? (0, 0)
            let it = try addItem(to: target, NewItem(kind: .note, content: ItemContent(text: p.text), color: p.color,
                                                     placement: .at(x: (origin.x + pos.x).rounded(), y: (origin.y + pos.y).rounded())))
            createdIds.append(it.id)
            itemIds.append(it.id)
            if let parent = p.parent {
                connectionIds.append(try connect(from: createdIds[parent], to: it.id).id)
            }
        }
        return MarkdownImportResult(boardId: target, createdBoard: created, itemIds: itemIds, connectionIds: connectionIds)
    }
}
