import LienzoCore
import SwiftUI

/// What the template gallery lists (docs/SPEC.md «Templates»); apart from the views so plain tests cover it.
enum TemplateGallery {
    /// The «Sugeridas» pseudo-category, first in the list.
    static let featured = "featured"

    struct Category: Identifiable, Equatable {
        let id: String
        let title: String
        let count: Int
    }

    /// «Sugeridas» and the categories of the bank, with how many templates each has. Titles in Spanish, like the app.
    static var categories: [Category] {
        [Category(id: featured, title: "Sugeridas", count: Templates.featured.count)]
            + Templates.categories.map { Category(id: $0.id, title: $0.title.es, count: Templates.inCategory($0.id).count) }
    }

    /// A search wins over the category.
    static func found(query: String, category: String) -> [TemplatePreset] {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return Templates.search(query) }
        return category == featured ? Templates.featured : Templates.inCategory(category)
    }

    static func heading(query: String, category: String, count: Int) -> String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return count == 1 ? "1 resultado" : "\(count) resultados" }
        return categories.first { $0.id == category }?.title ?? ""
    }
}

/// A small picture of a template: its cards as plain shapes, in their colors.
struct TemplatePicture: View {
    let id: String

    @MainActor private static var cache: [String: TemplatePreview] = [:]

    @MainActor private static func preview(_ id: String) -> TemplatePreview? {
        if let cached = cache[id] { return cached }
        guard let made = try? Templates.preview(id) else { return nil }
        cache[id] = made
        return made
    }

    var body: some View {
        let preview = Self.preview(id)
        Canvas { context, size in
            guard let preview else { return }
            // The template keeps its proportions, centred in the box.
            let pad: CGFloat = 6
            let aspect = min(max(CGFloat(preview.aspect), 0.4), 4)
            let room = CGSize(width: max(1, size.width - pad * 2), height: max(1, size.height - pad * 2))
            let w = min(room.width, room.height * aspect)
            let h = w / aspect
            let origin = CGPoint(x: (size.width - w) / 2, y: (size.height - h) / 2)
            for s in preview.shapes {
                let rect = CGRect(x: origin.x + CGFloat(s.x) * w, y: origin.y + CGFloat(s.y) * h,
                                  width: max(1.5, CGFloat(s.w) * w), height: max(1.5, CGFloat(s.h) * h))
                let look = s.look.flatMap { ElementLook(rawValue: $0) }
                let radius: CGFloat = look == .pill || look == .ellipse ? rect.height / 2 : (s.kind == .column ? 3 : 1.5)
                let path = Path(roundedRect: rect, cornerRadius: radius)
                if s.kind == .column {
                    context.fill(path, with: .color(Theme.columnBackground))
                } else if look == .text {
                    context.fill(path, with: .color(Color.primary.opacity(0.35)))
                } else if look == .sticky {
                    context.fill(path, with: .color(Theme.stickyFill(s.color)))
                } else {
                    let fill: Color = s.kind == .board ? Theme.selection.opacity(0.18) : (s.color == nil ? Theme.cardBackground : Theme.stickyFill(s.color))
                    context.fill(path, with: .color(fill))
                    context.stroke(path, with: .color(Color.primary.opacity(0.28)), lineWidth: 0.8)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityHidden(true)
    }
}

/// «Plantillas»: the bank by category with a search field, the language of its words and the two ways of using one.
struct TemplatesPanel: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var category = TemplateGallery.featured
    @State private var chosen: String?

    var body: some View {
        let language = app.templateLanguage
        let found = TemplateGallery.found(query: query, category: category)
        let selected = found.first { $0.id == chosen } ?? found.first
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Buscar: retro, kanban, mapa mental…", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if let selected { use(selected, onNewBoard: !app.hasBoard) } }
                    .accessibilityIdentifier(AccessibilityID.templatesSearch)
                Picker("Idioma de la plantilla", selection: Binding(get: { app.templateLanguage }, set: { app.setTemplateLanguage($0) })) {
                    Text("Español").tag(TemplateLanguage.es)
                    Text("English").tag(TemplateLanguage.en)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier(AccessibilityID.templatesLanguage)
            }
            .padding(12)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(TemplateGallery.categories) { c in
                            let isSelected = !searching && category == c.id
                            Button {
                                query = ""
                                category = c.id
                                chosen = nil
                            } label: {
                                HStack {
                                    Text(c.title).fontWeight(isSelected ? .semibold : .regular)
                                    Spacer(minLength: 6)
                                    Text("\(c.count)").foregroundStyle(Theme.secondaryText)
                                }
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(isSelected ? 0.10 : 0)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(AccessibilityID.templatesCategory(c.id))
                        }
                    }
                    .padding(10)
                }
                .frame(width: 150)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(TemplateGallery.heading(query: query, category: category, count: found.count))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                            ForEach(found) { t in tile(t, language: language, isSelected: selected?.id == t.id) }
                        }
                        if found.isEmpty {
                            Text("Ninguna plantilla coincide").foregroundStyle(Theme.secondaryText).frame(maxWidth: .infinity).padding(.top, 30)
                        }
                    }
                    .padding(12)
                }
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected?.title[language] ?? "Elige una plantilla").font(.system(size: 13, weight: .semibold))
                    Text(selected?.summary[language] ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button("Crear un tablero nuevo") { if let selected { use(selected, onNewBoard: true) } }
                    .disabled(selected == nil)
                    .accessibilityIdentifier(AccessibilityID.templatesUseNew)
                Button("Usar en este tablero") { if let selected { use(selected, onNewBoard: false) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || !app.hasBoard)
                    .accessibilityIdentifier(AccessibilityID.templatesUseHere)
            }
            .padding(12)
        }
        .frame(minWidth: 320, idealWidth: 720, maxWidth: 720, minHeight: 360, idealHeight: 520, maxHeight: 520)
        .accessibilityIdentifier(AccessibilityID.templatesPanel)
    }

    private func use(_ preset: TemplatePreset, onNewBoard: Bool) {
        app.useTemplate(preset, onNewBoard: onNewBoard)
    }

    private func tile(_ t: TemplatePreset, language: TemplateLanguage, isSelected: Bool) -> some View {
        Button { chosen = t.id } label: {
            VStack(alignment: .leading, spacing: 4) {
                TemplatePicture(id: t.id).frame(height: 74)
                Text(t.title[language]).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(t.summary[language]).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Theme.selection : Theme.cardBorder, lineWidth: isSelected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(t.title[language]). \(t.summary[language])")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.template(t.id))
    }
}

/// Toolbar button that opens `TemplatesPanel`.
struct TemplatesToolbarButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Button { app.showsTemplates.toggle() } label: { Label("Plantillas", systemImage: "rectangle.3.group") }
            .help("Retros, planificación, diagramas y más, listos para usar (⇧⌘P)")
            .accessibilityIdentifier(AccessibilityID.toolbarTemplates)
            .popover(isPresented: $app.showsTemplates) { TemplatesPanel().environment(app) }
    }
}

/// On an empty board, near the bottom: the featured templates, one tap away. Apart from `EmptyBoardHint`, which
/// never takes touches, and away from the centre, where a double tap makes a note.
struct EmptyBoardTemplates: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.document.board != nil, app.document.items.isEmpty, app.canvas.editing == nil {
            VStack(spacing: 8) {
                Text("O empieza con una plantilla").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Templates.featured) { t in
                            Button { app.useTemplate(t, onNewBoard: false) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    TemplatePicture(id: t.id).frame(width: 112, height: 50)
                                    Text(t.title[app.templateLanguage]).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                }
                                .padding(7)
                                .frame(width: 126, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.cardBackground))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(t.title[app.templateLanguage])
                            .accessibilityIdentifier(AccessibilityID.canvasTemplate(t.id))
                        }
                        Button("Ver las \(Templates.all.count) plantillas") { app.showsTemplates = true }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier(AccessibilityID.canvasTemplatesAll)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .frame(maxWidth: 860)
            .padding(.bottom, 84)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .accessibilityIdentifier(AccessibilityID.canvasTemplates)
        }
    }
}
