import LienzoCore
import SwiftUI

/// Rendered markdown of a note card (checklists are clickable).
///
/// Links (`[[wiki links]]`, deep links, web links) are opened by the card's own click (`linkHits`):
/// the card's move / tap / double-tap gestures receive the clicks, so links rendered inside the note's
/// `Text` would otherwise never see them (macOS).
struct NoteCardView: View {
    let itemId: String
    let text: String
    /// Filled while drawing with the frames (in the note's coordinates, which are the card's) of its links.
    var linkHits: NoteLinkHits?
    /// The element the note is drawn as: text size, padding and alignment.
    var look: ElementLook?
    /// Free text drawn at another size (`Item.fontScale`): letters, spacing and padding grow with it.
    var fontScale: CGFloat = 1
    let onToggleTask: (Int) -> Void

    static let space = "noteCard"

    var body: some View {
        let blocks = RenderedNoteCache.shared.blocks(for: text)
        let isShape = look?.isShape ?? false
        let k = fontScale
        VStack(alignment: isShape ? .center : .leading, spacing: 5 * k) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .multilineTextAlignment(isShape ? .center : .leading)
        .padding((look?.textPadding ?? Theme.cardPadding) * k)
        .frame(maxWidth: .infinity, minHeight: look == nil ? CardMetrics.minAutoHeight : nil, alignment: isShape ? .top : .topLeading)
        .font(.system(size: (look?.fontSize ?? Theme.noteFontSize) * k, weight: isShape ? .medium : .regular))
        .textSelection(.disabled)
        .coordinateSpace(name: Self.space)
        .onChange(of: text, initial: true) { _, _ in
            linkHits?.keep(blocks: Set(blocks.filter(\.hasLinks).map(\.line)))
        }
    }

    /// The block's text; with links, drawn by a renderer that records where each link is.
    @ViewBuilder
    private func blockText(_ block: RenderedBlock) -> some View {
        if #available(macOS 15.0, iOS 18.0, *), block.hasLinks, let linkHits {
            NoteLinkHits.text(for: block.attributed)
                .textRenderer(NoteLinkRenderer(block: block.line, hits: linkHits))
                .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .named(Self.space)).origin }) { origin in
                    linkHits.setOrigin(origin, block: block.line)
                }
        } else {
            Text(block.attributed)
        }
    }

    @ViewBuilder
    private func blockView(_ block: RenderedBlock) -> some View {
        switch block.kind {
        case .heading(let level):
            blockText(block)
                .font(.system(size: (level == 1 ? 19 : level == 2 ? 16 : 14) * (look?.fontSize ?? Theme.noteFontSize) * fontScale / Theme.noteFontSize, weight: level <= 2 ? .bold : .semibold))
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph:
            blockText(block)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let indent):
            listRow(indent: indent) {
                Text("•").foregroundStyle(Theme.secondaryText)
            } content: {
                blockText(block)
            }
        case .ordered(let indent, let number):
            listRow(indent: indent) {
                Text(number).foregroundStyle(Theme.secondaryText).monospacedDigit()
            } content: {
                blockText(block)
            }
        case .task(let indent, let checked):
            listRow(indent: indent) {
                Button {
                    onToggleTask(block.line)
                } label: {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? Theme.selection : Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(checked ? "Tarea completada" : "Tarea pendiente")
                .accessibilityIdentifier(AccessibilityID.cardTask(itemId, line: block.line))
            } content: {
                blockText(block)
                    .strikethrough(checked, color: Theme.secondaryText)
                    .foregroundStyle(checked ? Theme.secondaryText : Color.primary)
            }
        case .quote:
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.cardBorder).frame(width: 3)
                blockText(block).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code:
            Text(block.plain)
                .font(.system(size: (Theme.noteFontSize - 1) * fontScale, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(Theme.cardBorder).frame(height: 1).padding(.vertical, 3)
        case .spacer:
            Color.clear.frame(height: 4 * fontScale)
        }
    }

    private func listRow<Marker: View, Content: View>(indent: Int, @ViewBuilder marker: () -> Marker,
                                                       @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            marker()
            content().fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, CGFloat(indent) * 14 * fontScale)
    }
}

/// A parsed block with its inline markdown already rendered.
struct RenderedBlock: Identifiable {
    var line: Int
    var kind: MarkdownBlock.Kind
    var attributed: AttributedString
    var plain: String
    var id: Int { line }
    var hasLinks: Bool { attributed.runs.contains { $0.link != nil } }
}

/// Marks the part of a note's text that is a link (read back by `NoteLinkRenderer`).
struct NoteLinkAttribute: TextAttribute {
    var url: URL
}

/// Draws a block of a note and records the bounds of its link runs in `hits`. (Before macOS 15 /
/// iOS 18 links are left to the text's own handling.)
@available(macOS 15.0, iOS 18.0, *)
struct NoteLinkRenderer: TextRenderer {
    let block: Int
    let hits: NoteLinkHits

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var links: [NoteLinkHits.Link] = []
        for line in layout {
            for run in line {
                if let url = run[NoteLinkAttribute.self]?.url {
                    links.append(NoteLinkHits.Link(frame: run.typographicBounds.rect, url: url))
                }
            }
            context.draw(line)
        }
        hits.setLinks(links, block: block)
    }
}

/// Where the links of a rendered note are, so a click on the card can open the link under it.
/// Written while SwiftUI draws the note, read by the card's tap gesture (hence the lock).
final class NoteLinkHits: @unchecked Sendable {
    struct Link: Equatable {
        var frame: CGRect
        var url: URL
    }

    private struct Block {
        var origin: CGPoint = .zero
        var links: [Link] = []
    }

    private let lock = NSLock()
    private var blocks: [Int: Block] = [:]

    /// Text of a block where every link run carries a `NoteLinkAttribute` with its URL.
    static func text(for attributed: AttributedString) -> Text {
        var segments: [Text] = []
        for run in attributed.runs {
            let segment = Text(AttributedString(attributed[run.range]))
            segments.append(run.link.map { segment.customAttribute(NoteLinkAttribute(url: $0)) } ?? segment)
        }
        guard var text = segments.first else { return Text(attributed) }
        for segment in segments.dropFirst() { text = Text("\(text)\(segment)") }
        return text
    }

    func setLinks(_ links: [Link], block: Int) {
        lock.withLock { blocks[block, default: Block()].links = links }
    }

    func setOrigin(_ origin: CGPoint, block: Int) {
        lock.withLock { blocks[block, default: Block()].origin = origin }
    }

    /// Forgets blocks that no longer exist (or no longer have links) after the note changed.
    func keep(blocks lines: Set<Int>) {
        lock.withLock { blocks = blocks.filter { lines.contains($0.key) } }
    }

    /// The link under `point` (note / card coordinates), if any. Links get a little slack around
    /// their glyphs so a click on the underline or between two words of the link still opens it.
    func url(at point: CGPoint) -> URL? {
        lock.withLock {
            for block in blocks.values {
                for link in block.links where link.frame.offsetBy(dx: block.origin.x, dy: block.origin.y)
                    .insetBy(dx: -2, dy: -2).contains(point) {
                    return link.url
                }
            }
            return nil
        }
    }
}

/// Cache of rendered notes keyed by their text (re-rendering markdown on every frame is wasteful).
final class RenderedNoteCache: @unchecked Sendable {
    static let shared = RenderedNoteCache()

    private final class Entry {
        let blocks: [RenderedBlock]
        init(_ blocks: [RenderedBlock]) { self.blocks = blocks }
    }

    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 2000
        return cache
    }()

    func blocks(for text: String) -> [RenderedBlock] {
        if let hit = cache.object(forKey: text as NSString) { return hit.blocks }
        let blocks = MarkdownParser.parse(text).map { block in
            RenderedBlock(line: block.line, kind: block.kind,
                          attributed: block.kind == .code ? AttributedString(block.text) : MarkdownParser.inline(block.text),
                          plain: block.text)
        }
        cache.setObject(Entry(blocks), forKey: text as NSString)
        return blocks
    }
}
