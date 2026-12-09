import SwiftUI

/// Sheet asking for the URL of a new link or YouTube video card.
struct URLPromptSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let kind: URLPromptKind
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .video ? "Añadir video de YouTube" : "Añadir enlace")
                .font(.headline)
            TextField(kind == .video ? "https://www.youtube.com/watch?v=…" : "https://…", text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 380)
                .focused($focused)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .onSubmit(confirm)
                .accessibilityIdentifier(AccessibilityID.urlSheetField)
            HStack {
                #if os(iOS)
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                    text = first
                }
                .labelStyle(.titleAndIcon)
                #endif
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.urlSheetCancel)
                Button("Añadir", action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier(AccessibilityID.urlSheetConfirm)
            }
        }
        .padding(20)
        .onAppear {
            #if os(macOS)
            // iPadOS asks for permission when an app reads the pasteboard on its own: the iPad sheet
            // offers a paste button instead.
            if let clip = Pasteboard.string(),
               clip.hasPrefix("http"), !clip.contains("\n") { text = clip }
            #endif
            focused = true
        }
    }

    private func confirm() {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        // The card appears at once; its preview loads on the canvas.
        if app.createLink(from: raw, kind: kind) { dismiss() }
    }
}
