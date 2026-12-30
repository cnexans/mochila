import LienzoCore
import SwiftUI

/// «Mover a…»: picks where a board or folder goes: «Biblioteca (raíz)», a folder or (for boards) another board.
/// The item itself, what is inside it and its current container are disabled (docs/SPEC.md «Folders»).
struct MoveToSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: MoveRequest

    var body: some View {
        let rows = app.moveDestinations(for: request.item)
        VStack(alignment: .leading, spacing: 12) {
            Text("Mover «\(app.sidebarTitle(request.item))» a…")
                .font(.headline)
                .lineLimit(1)
            List {
                ForEach(rows) { row in
                    Button {
                        app.move(request.item, to: row.destination)
                        dismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: symbol(row))
                                .foregroundStyle(Theme.secondaryText)
                                .frame(width: 18)
                            Text(row.title)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, CGFloat(max(0, row.depth - 1)) * 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(row.isDisabled)
                    .opacity(row.isDisabled ? 0.4 : 1)
                    .accessibilityIdentifier(row.destination == .root
                        ? AccessibilityID.moveToRoot : AccessibilityID.moveToDestination(row.id))
                }
            }
            #if os(macOS)
            .frame(minWidth: 340, minHeight: 280)
            #endif
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.moveToCancel)
            }
        }
        .padding(20)
        .accessibilityIdentifier(AccessibilityID.moveToSheet)
    }

    private func symbol(_ row: MoveDestinationRow) -> String {
        switch row.destination {
        case .root: return "books.vertical"
        case .folder: return "folder"
        case .board: return "square.grid.2x2"
        }
    }
}
