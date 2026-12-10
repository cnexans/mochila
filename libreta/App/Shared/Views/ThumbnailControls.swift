import LibretaCore
import SwiftUI

/// «Todas / Marcadas» above the page thumbnails (Mac and iPad): only the bookmarked pages when «Marcadas».
struct ThumbnailFilter: View {
    @Bindable var model: EditorModel

    var body: some View {
        Picker("Páginas", selection: $model.thumbnailsBookmarkedOnly) {
            Text("Todas").tag(false)
            #if os(iOS)
            // The iPad's 128 pt rail cut «Marcadas» to «Marca…» at the default text size: the bookmark the
            // thumbnails show, labeled «Marcadas» for VoiceOver.
            Label("Marcadas", systemImage: "bookmark.fill").labelStyle(.iconOnly).tag(true)
            #else
            Text("Marcadas").tag(true)
            #endif
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Mostrar páginas")
        .accessibilityIdentifier(AccessibilityID.thumbnailsFilter)
    }
}

/// The space after the last thumbnail: pages dropped there go to the end of the notebook.
struct ThumbnailEndDrop: View {
    let model: EditorModel
    @State private var targeted = false

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(height: 44)
            .overlay(alignment: .top) {
                if targeted { Rectangle().fill(Theme.accent).frame(height: 3) }
            }
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { items, _ in
                targeted = false
                let ids = items.compactMap { $0.hasPrefix("libreta-page:") ? String($0.dropFirst(13)) : nil }
                guard !ids.isEmpty else { return false }
                model.dropPages(ids, before: nil)
                return true
            } isTargeted: { targeted = $0 }
            .accessibilityHidden(true)
    }
}

/// The «Portada» tile on top of the page thumbnails (docs/mockups/Main), Mac and iPad alike: the cover as in the
/// library; a click / tap opens «Cambiar portada».
struct ThumbnailCoverTile: View {
    let model: EditorModel
    let app: AppModel
    let width: Double

    var body: some View {
        Button {
            model.commitTextIfNeeded()
            model.coverSheetShown = true
        } label: {
            VStack(spacing: 4) {
                NotebookCoverView(notebook: model.notebook, firstPage: model.pages.first, width: width, service: app.thumbnails)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                Text("Portada").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Portada de \(model.notebook.title)")
        .accessibilityHint("Cambiar portada")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(AccessibilityID.thumbnailCover)
    }
}
