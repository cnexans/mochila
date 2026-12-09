import LienzoCore
import SwiftUI

/// Back / forward / parent buttons and the path of the current board (each segment navigates).
struct BreadcrumbView: View {
    @Environment(AppModel.self) private var app

    /// Ancestors shown before collapsing the rest into "…".
    private let maxAncestors = 3

    var body: some View {
        HStack(spacing: 4) {
            ControlGroup {
                Button { app.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!app.navigation.canGoBack)
                    .help("Atrás (⌘[)")
                    .accessibilityLabel("Atrás")
                    .accessibilityIdentifier(AccessibilityID.breadcrumbBack)
                Button { app.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!app.navigation.canGoForward)
                    .help("Adelante (⌘])")
                    .accessibilityLabel("Adelante")
                    .accessibilityIdentifier(AccessibilityID.breadcrumbForward)
            }
            Button { app.goToParent() } label: { Image(systemName: "arrow.up") }
                .disabled(!app.canGoToParent)
                .help("Tablero padre (⌘↑)")
                .accessibilityLabel("Tablero padre")
                .accessibilityIdentifier(AccessibilityID.breadcrumbParent)
            if let board = app.currentBoard {
                path(for: board)
                    .padding(.leading, 6)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.breadcrumb)
    }

    private func path(for board: Board) -> some View {
        let ancestors = app.document.ancestors
        let shown = Array(ancestors.suffix(maxAncestors))
        return HStack(spacing: 3) {
            if ancestors.count > shown.count {
                Menu {
                    ForEach(ancestors.prefix(ancestors.count - shown.count), id: \.id) { ancestor in
                        Button(ancestor.title) { app.navigate(to: ancestor.id) }
                    }
                } label: {
                    Text("…")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                separator
            }
            ForEach(shown, id: \.id) { ancestor in
                Button(ancestor.title) { app.navigate(to: ancestor.id) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .accessibilityIdentifier(AccessibilityID.breadcrumbSegment(ancestor.id))
                separator
            }
            Text(board.title)
                .fontWeight(.semibold)
                .lineLimit(1)
                .accessibilityIdentifier(AccessibilityID.breadcrumbSegment(board.id))
        }
        .font(.system(size: 13))
        .frame(maxWidth: 520, alignment: .leading)
    }

    private var separator: some View {
        Text("›").foregroundStyle(Theme.secondaryText)
    }
}
