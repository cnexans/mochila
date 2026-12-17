import LienzoCore
import SwiftUI

/// Reference card: "↗ REFERENCIA", target title and path. The dashed blue border is drawn by the
/// card chrome.
struct RefCardView: View {
    let info: RefCardInfo?
    /// «Fuera de la selección» when sync keeps the target board outside this device's selection.
    var sync: SyncCardContext? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("↗ REFERENCIA")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Theme.reference)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let info, info.cardTitle != nil {
                Text("en \(info.boardTitle)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(info?.exists == false ? Color.red : Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            OutOfSelectionBadge(context: sync, boardId: info?.targetBoardId)
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, minHeight: CardMetrics.minAutoHeight, alignment: .topLeading)
    }

    private var title: String {
        guard let info else { return "Referencia" }
        return info.cardTitle ?? info.boardTitle
    }

    private var subtitle: String {
        guard let info else { return "" }
        if !info.exists { return info.targetBoardId == nil || info.path.isEmpty ? "Destino eliminado" : "Tarjeta eliminada · \(info.path)" }
        return info.path
    }
}
