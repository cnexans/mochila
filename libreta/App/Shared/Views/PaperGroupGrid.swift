import SwiftUI
import LibretaCore

/// The template choices of every picker («Nueva libreta», «Añadir página», «Cambiar papel»), in the sections of
/// `PaperGroup`: Esenciales, Escritura, Música. Each picker draws its own cell.
struct PaperGroupGrid<Cell: View>: View {
    let columns: [GridItem]
    var rowSpacing: CGFloat = 8
    @ViewBuilder let cell: (PaperTemplate) -> Cell

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(PaperGroup.allCases, id: \.self) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.displayName).scaledFont(11, weight: .semibold, relativeTo: .caption)
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(AccessibilityID.paperGroup(group.rawValue))
                    LazyVGrid(columns: columns, spacing: rowSpacing) {
                        ForEach(group.templates, id: \.self) { cell($0) }
                    }
                }
            }
        }
    }
}
