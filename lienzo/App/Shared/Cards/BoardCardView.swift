import LienzoCore
import SwiftUI

/// Child board card: title, preview grid of its first cards and "Sub-tablero · N tarjetas".
struct BoardCardView: View {
    let info: BoardCardInfo?
    /// «Fuera de la selección» when sync keeps the child board outside this device's selection.
    var sync: SyncCardContext? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2.fill")
                    .foregroundStyle(Theme.selection)
                Text(info?.title ?? "Tablero")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
            }
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            OutOfSelectionBadge(context: sync, boardId: info?.boardId)
            Text(footer)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: String {
        guard let info, info.exists else { return "Tablero eliminado" }
        let cards = info.itemCount == 1 ? "1 tarjeta" : "\(info.itemCount) tarjetas"
        return "Sub-tablero · \(cards)"
    }

    @ViewBuilder private var preview: some View {
        let tiles = info?.preview ?? []
        if tiles.isEmpty {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.cardBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .overlay(Text("Vacío").font(.system(size: 11)).foregroundStyle(Theme.secondaryText))
        } else {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            let index = row * 3 + column
                            if index < tiles.count {
                                PreviewTile(tile: tiles[index])
                            } else {
                                Color.clear
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct PreviewTile: View {
    let tile: BoardCardInfo.Tile

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Theme.cardFill(tile.color))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(tile.color == nil ? Theme.cardBorder : Theme.accent(tile.color).opacity(0.5), lineWidth: 0.5)
            )
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Image(systemName: CardIcon.symbol(for: tile.kind))
                        .font(.system(size: 7))
                        .foregroundStyle(Theme.secondaryText)
                    Text(tile.title)
                        .font(.system(size: 6))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                }
                .padding(3)
            }
            .clipped()
    }
}

/// SF Symbols per card kind.
enum CardIcon {
    static func symbol(for kind: ItemKind) -> String {
        switch kind {
        case .note: return "text.alignleft"
        case .link: return "link"
        case .video: return "play.rectangle.fill"
        case .image: return "photo"
        case .board: return "square.grid.2x2"
        case .ref: return "arrow.up.right"
        case .column: return "rectangle.split.3x1"
        }
    }
}
