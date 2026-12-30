import LienzoCore
import SwiftUI

/// Inline editors drawn in screen space above the cards (AppKit text views do not render well
/// inside a scaled SwiftUI hierarchy, so editors are sized with the zoom instead).
struct InlineEditorsLayer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let editing = app.canvas.editing, let item = app.document.item(editing.itemId),
               let frame = app.displayFrame(editing.itemId) {
                let screen = app.canvas.viewport.toScreen(frame)
                switch editing.mode {
                case .noteText:
                    NoteEditorOverlay(item: item, screenFrame: screen, scale: app.canvas.viewport.scale)
                        .id(editing.itemId)
                    if let state = app.canvas.wikiAutocomplete, state.itemId == item.id {
                        let suggestions = app.wikiSuggestions
                        if !suggestions.isEmpty {
                            WikiAutocompletePopover(state: state, suggestions: suggestions)
                                .offset(x: popoverX(screen.minX + state.caretRect.minX - 12),
                                        y: popoverY(screen: screen, caret: state.caretRect, rows: suggestions.count))
                        }
                    }
                case .title:
                    TitleEditorOverlay(item: item, screenFrame: screen, scale: app.canvas.viewport.scale)
                        .id(editing.itemId)
                }
            }
            if let label = app.canvas.labelEditing, let point = labelPosition(label.connectionId) {
                ConnectionLabelEditor(point: point)
                    .id(label.connectionId)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Keeps the popover inside the canvas horizontally.
    /// Below the caret, or above it when the visible canvas (minus an on-screen keyboard) has no
    /// room below.
    private func popoverY(screen: CGRect, caret: CGRect, rows: Int) -> CGFloat {
        let below = screen.minY + caret.maxY + 6
        let height = WikiAutocompletePopover.estimatedHeight(rows: rows)
        let visibleBottom = app.canvas.canvasSize.height - app.canvas.occludedBottom
        guard below + height > visibleBottom else { return below }
        let above = screen.minY + caret.minY - 6 - height
        return above >= 0 ? above : below
    }

    private func popoverX(_ x: CGFloat) -> CGFloat {
        let width = app.canvas.canvasSize.width
        guard width > WikiAutocompletePopover.width else { return x }
        return min(max(4, x), width - WikiAutocompletePopover.width - 4)
    }

    private func labelPosition(_ connectionId: String) -> CGPoint? {
        guard let connection = app.document.connectionsById[connectionId],
              let from = app.displayFrame(connection.fromId), let to = app.displayFrame(connection.toId) else { return nil }
        let viewport = app.canvas.viewport
        if let route = app.connectionRoute(connection) { return viewport.toScreen(CGPoint(route.midpoint)) }
        let a = viewport.toScreen(from), b = viewport.toScreen(to)
        return CGPoint(x: (a.midX + b.midX) / 2, y: (a.midY + b.midY) / 2)
    }
}

/// Note markdown editor covering the note card.
private struct NoteEditorOverlay: View {
    @Environment(AppModel.self) private var app
    let item: Item
    let screenFrame: CGRect
    let scale: CGFloat
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let text = Binding(get: { app.canvas.editing?.text ?? "" }, set: { app.updateEditingText($0) })
        if let look = item.look { element(look, text: text) } else { card(text: text) }
    }

    /// The element with its text being edited in place.
    private func element(_ look: ElementLook, text: Binding<String>) -> some View {
        let area = look.textArea
        let width = screenFrame.width * area.w
        let icon = look.isShape ? item.content.icon : nil
        let iconHeight = icon == nil ? 0 : (ElementLook.iconSize + 4) * scale
        let height = max(screenFrame.height, (contentHeight + iconHeight) / area.h)
        let origin = look.isShape
            ? CGPoint(x: (screenFrame.width - width) / 2 - (look == .queue ? screenFrame.width * 0.04 : 0),
                      y: (height - contentHeight - iconHeight) / 2 + iconHeight + (look == .cylinder ? height * 0.09 : 0))
            : .zero
        return ZStack(alignment: .topLeading) {
            ElementBackground(look: look, color: item.color, scale: scale)
            ElementShape(look: look, scale: scale).inset(by: -2.5).stroke(Theme.selection, lineWidth: 2)
            if let icon {
                ElementIconView(name: icon, size: ElementLook.iconSize * scale)
                    .frame(width: width)
                    .offset(x: origin.x, y: origin.y - iconHeight + 10 * scale)
            }
            // Free text at its own size (`Item.fontScale`).
            editor(text: text, fontSize: look.fontSize * CGFloat(item.fontScale), inset: look.textPadding * CGFloat(item.fontScale),
                   centered: look.isShape, origin: origin)
                .frame(width: width, height: max(contentHeight, 1))
                .offset(x: origin.x, y: origin.y)
        }
        .frame(width: screenFrame.width, height: height, alignment: .topLeading)
        .offset(x: screenFrame.minX, y: screenFrame.minY)
    }

    /// `origin`: where the editor is inside the card, which the `[[` suggestions are placed from.
    private func editor(text: Binding<String>, fontSize: CGFloat, inset: CGFloat, centered: Bool = false, origin: CGPoint = .zero) -> some View {
        NoteTextEditor(text: text, fontSize: fontSize * scale, inset: inset * scale, centered: centered,
                       selectsAll: app.canvas.editing?.selectsAll ?? false,
                       onHeightChange: { h in
                           if abs(h - contentHeight) > 0.5 { contentHeight = h }
                       },
                       onWikiQuery: { query in
                           var query = query
                           query?.caretRect.origin.x += origin.x
                           query?.caretRect.origin.y += origin.y
                           app.updateWikiAutocomplete(query)
                       },
                       onWikiCommand: { app.handleWikiEditorCommand($0) },
                       onBridge: { app.noteEditorBridge = $0 },
                       onBridgeRemoved: { removed in
                           if app.noteEditorBridge === removed { app.noteEditorBridge = nil }
                       })
        .accessibilityIdentifier(AccessibilityID.noteEditor)
    }

    private func card(text: Binding<String>) -> some View {
        editor(text: text, fontSize: Theme.noteFontSize, inset: Theme.cardPadding)
        .frame(width: screenFrame.width, height: max(screenFrame.height, contentHeight))
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius * scale, style: .continuous)
                .fill(Theme.cardFill(item.color))
                .shadow(color: Theme.cardShadow, radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius * scale, style: .continuous)
                .inset(by: -2.5).stroke(Theme.selection, lineWidth: 2)
        )
        .offset(x: screenFrame.minX, y: screenFrame.minY)
    }
}

/// `[[` suggestions below the caret: boards (title + path) and "Crear sub-tablero «…»".
private struct WikiAutocompletePopover: View {
    static let width: CGFloat = 300

    /// Header + rows (title and path) + padding.
    static func estimatedHeight(rows: Int) -> CGFloat { 30 + CGFloat(rows) * 36 + 4 }
    @Environment(AppModel.self) private var app
    let state: WikiAutocompleteState
    let suggestions: [WikiSuggestion]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.query.isEmpty ? "Enlazar a un tablero" : "Tableros que coinciden con «\(state.query)»")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                row(suggestion, index: index)
            }
        }
        .padding(.bottom, 4)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sugerencias de enlaces")
        .accessibilityIdentifier(AccessibilityID.wikiAutocomplete)
    }

    @ViewBuilder
    private func row(_ suggestion: WikiSuggestion, index: Int) -> some View {
        let selected = index == state.selectedIndex
        Button {
            app.acceptWikiSuggestion(at: index)
        } label: {
            HStack(spacing: 8) {
                switch suggestion {
                case .board(let entry):
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(selected ? Color.white : Theme.selection)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.board.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Text(entry.path)
                            .font(.system(size: 10))
                            .foregroundStyle(selected ? Color.white.opacity(0.8) : Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                case .create(let title):
                    Image(systemName: "plus.square.on.square")
                        .foregroundStyle(selected ? Color.white : Theme.selection)
                        .frame(width: 16)
                    Text("Crear sub-tablero «\(title)»")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(selected ? Theme.selection : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .onHover { if $0 { app.selectWikiSuggestion(at: index) } }
        .accessibilityIdentifier(identifier(for: suggestion))
    }

    private func identifier(for suggestion: WikiSuggestion) -> String {
        switch suggestion {
        case .board(let entry): return AccessibilityID.wikiAutocompleteBoard(entry.board.id)
        case .create: return AccessibilityID.wikiAutocompleteCreate
        }
    }
}

/// Title field for columns, board cards, links, videos and images.
private struct TitleEditorOverlay: View {
    @Environment(AppModel.self) private var app
    let item: Item
    let screenFrame: CGRect
    let scale: CGFloat
    @FocusState private var focused: Bool

    var body: some View {
        let text = Binding(get: { app.canvas.editing?.text ?? "" }, set: { app.updateEditingText($0) })
        let fontSize = max(11, 14 * scale)
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, weight: .semibold))
            .focused($focused)
            .onSubmit { app.commitEditing() }
            .padding(.horizontal, 8 * scale)
            .padding(.vertical, 6 * scale)
            .frame(width: max(120, screenFrame.width))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.cardBackground)
                    .shadow(color: Theme.cardShadow, radius: 4, y: 1)
            )
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.selection, lineWidth: 2))
            .offset(x: screenFrame.minX, y: screenFrame.minY + 4 * scale)
            .onAppear { focused = true }
            .accessibilityIdentifier(AccessibilityID.titleEditor)
    }

    private var placeholder: String {
        switch item.kind {
        case .column: return "Título de la columna"
        case .board: return "Nombre del tablero"
        default: return "Título"
        }
    }
}

/// Text field for a connection label, centered on the connection midpoint.
private struct ConnectionLabelEditor: View {
    @Environment(AppModel.self) private var app
    let point: CGPoint
    @FocusState private var focused: Bool

    var body: some View {
        let text = Binding(get: { app.canvas.labelEditing?.text ?? "" }, set: { app.canvas.labelEditing?.text = $0 })
        TextField("Etiqueta", text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .multilineTextAlignment(.center)
            .focused($focused)
            .onSubmit { app.commitLabelEditing() }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: 180)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.selection, lineWidth: 1.5))
            .position(point)
            .onAppear { focused = true }
            .accessibilityIdentifier(AccessibilityID.connectionLabelEditor)
    }
}
