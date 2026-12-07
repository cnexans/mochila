import LienzoCore
import SwiftUI

/// Shown when the library has no boards yet.
struct EmptyLibraryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.secondaryText)
            Text("Todavía no hay tableros")
                .font(.title2.weight(.semibold))
            Text("Crea un tablero para empezar a organizar notas, enlaces, imágenes y videos.")
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button {
                app.createBoard(parentId: nil)
            } label: {
                Label("Crear tablero", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier(AccessibilityID.emptyLibraryCreateBoard)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvasBackground)
    }
}

/// Transient message at the bottom of the canvas.
struct StatusToast: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let message = app.statusMessage {
            HStack(spacing: 8) {
                Image(systemName: message.style == .error ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(message.style == .error ? Color.orange : Theme.selection)
                Text(message.text)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(3)
                Button {
                    app.statusMessage = nil
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cerrar")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(message.id)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityID.statusMessage)
        }
    }
}
