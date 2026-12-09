import LienzoCore
import SwiftUI

/// Column background and header. Its cards are separate canvas cards stacked on top of it
/// (see `CanvasLayout`), so dragging them in and out is the same gesture as moving any card.
struct ColumnCardView: View {
    let title: String
    let childCount: Int
    /// Insertion line (world y relative to the column top) while a card is dragged over it.
    let dropLineY: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(title.isEmpty ? "Columna" : title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(childCount)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            .padding(.horizontal, Theme.cardPadding + 2)
            .frame(height: CanvasLayout.columnHeader)
            if childCount == 0 {
                Text("Arrastra tarjetas aquí")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .topLeading) {
            if let dropLineY {
                Capsule()
                    .fill(Theme.selection)
                    .frame(height: 3)
                    .padding(.horizontal, CanvasLayout.columnInset - 2)
                    .offset(y: dropLineY - 1.5)
            }
        }
    }
}
