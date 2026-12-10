import SwiftUI

/// Progress of the background PDF export (`AppModel.exportActivity`): «Exportando PDF…», «n de N páginas», a bar
/// and «Cancelar». Sits above the message banners; the window stays usable meanwhile.
struct ExportProgressBanner: View {
    let activity: ExportActivity?

    var body: some View {
        if let a = activity {
            HStack(spacing: 12) {
                ProgressView(value: a.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 140)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.cancelled ? "Cancelando…" : a.label).font(.system(size: 13, weight: .medium))
                    Text(a.detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).monospacedDigit()
                }
                Button("Cancelar") { a.cancel() }
                    .disabled(a.cancelled)
                    .accessibilityHint("Detiene la exportación; no se guarda ningún archivo")
                    .accessibilityIdentifier(AccessibilityID.exportCancel)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card).shadow(color: .black.opacity(0.2), radius: 8, y: 3))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(a.label) \(a.detail)")
            .accessibilityIdentifier(AccessibilityID.exportProgress)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
