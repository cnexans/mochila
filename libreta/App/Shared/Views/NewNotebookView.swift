import LibretaCore
import SwiftUI

/// State of the new-notebook sheet (docs/SPEC.md "New notebook sheet"; default: classic green cover, ruled-medium,
/// organic, A4 portrait).
struct NotebookDraft: Equatable {
    var title = ""
    var design: CoverDesign = .classicGreen
    var coverColor = CoverDesign.classicGreen.classicColor ?? "#2F4A3A"
    var showTitle = true
    var photoAssetId: String?
    var template: PaperTemplate = .ruledMedium
    var paperColor: PaperColor = .organic
    var size: PaperSize = .a4
    var orientation: PaperOrientation = .portrait
    /// «Línea de margen» (ruled papers only; off by default).
    var margin = false

    var paper: PaperSpec {
        PaperSpec(template: template, color: paperColor, size: size, orientation: orientation,
                  margin: margin && PaperChoice.allowsMargin(template))
    }

    var cover: CoverSpec {
        CoverSpec(design: design, color: coverColor, showTitle: showTitle, imageAssetId: design == .photo ? photoAssetId : nil)
    }

    /// Title used when the field is empty.
    var effectiveTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? Titles.untitledNotebook : t
    }

    mutating func select(_ d: CoverDesign) {
        design = d
        coverColor = d.classicColor ?? CoverRenderer.defaultColor(for: d)
    }

    init() {}

    /// Starts from an existing notebook's cover («Cambiar portada»).
    init(notebook: Notebook) {
        title = notebook.title
        design = notebook.cover.design
        coverColor = notebook.cover.color
        showTitle = notebook.cover.showTitle
        photoAssetId = notebook.cover.imageAssetId
        let p = notebook.defaultPaper
        template = p.template; paperColor = p.color; size = p.size == .custom ? .a4 : p.size; orientation = p.orientation
        margin = p.margin
    }
}

/// Spanish names of cover choices (accessibility labels).
enum CoverNames {
    static func label(_ d: CoverDesign) -> String {
        switch d {
        case .classicGreen: return "Clásica verde"
        case .classicBlue: return "Clásica azul"
        case .classicRed: return "Clásica roja"
        case .classicMustard: return "Clásica mostaza"
        case .classicGray: return "Clásica gris"
        case .classicPink: return "Clásica rosa"
        case .stripes: return "Rayas diagonales"
        default: return d.displayName
        }
    }

    static func colorName(_ d: CoverDesign) -> String {
        switch d {
        case .classicGreen: return "Verde"
        case .classicBlue: return "Azul"
        case .classicRed: return "Rojo"
        case .classicMustard: return "Mostaza"
        case .classicGray: return "Gris"
        case .classicPink: return "Rosa"
        default: return d.displayName
        }
    }
}

/// The new-notebook sheet (docs/mockups/NewNotebook): live preview, title, 16 covers + color + own photo,
/// 16 templates in sections, 4 paper colors, size and orientation. Also used for «Cambiar portada» (`coverOnly`).
struct NewNotebookView: View {
    @State var draft: NotebookDraft
    let store: LibretaStore?
    let platform: PlatformServices?
    var coverOnly = false
    var onCancel: () -> Void
    var onCreate: (NotebookDraft) -> Void
    @State private var photo: CGImage?
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.border)
            #if os(iOS)
            // iPad: full screen; narrow windows (portrait, Split View) scroll the columns sideways.
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    columns.frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .top)
                }
            }
            // The on-screen keyboard (title) covers the bottom instead of shrinking and scrolling the columns.
            .ignoresSafeArea(.keyboard)
            #else
            columns
            #endif
        }
        .background(Theme.chrome)
        #if os(macOS)
        .frame(minWidth: coverOnly ? 640 : Self.macMinWidth, minHeight: 640)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.newNotebookSheet)
        .onAppear {
            if !coverOnly && Self.focusesTitleOnAppear { titleFocused = true }
            loadPhoto()
        }
    }

    /// Whether «Título» takes the keyboard when the sheet opens. Not on the Mac (review round 5): a focused field
    /// labeled «Título» makes macOS open its contacts AutoFill panel under it (`SafariPlatformSupportAutoCompleteWindow`),
    /// an empty window that covers the cover colors and «Foto propia…»; AppKit has no content type that opts out.
    /// On iPad the field is focused and the keyboard shows, as before.
    #if os(macOS)
    static let focusesTitleOnAppear = false
    #else
    static let focusesTitleOnAppear = true
    #endif

    /// Preview 260 + covers ≥ `coverColumnMinWidth` + paper 390 (+ dividers): the four cover columns never touch
    /// and their names never wrap (round 3: at 1000 pt the tiles touched and «Foto propia…» was squeezed to 10 pt).
    static let previewColumnWidth: CGFloat = 260
    static let paperColumnWidth: CGFloat = 390
    static let coverColumnMinWidth: CGFloat = 360
    static let macMinWidth: CGFloat = previewColumnWidth + coverColumnMinWidth + paperColumnWidth + 2

    private var columns: some View {
        HStack(alignment: .top, spacing: 0) {
            previewColumn
            Divider().overlay(Theme.border)
            coverColumn
            if !coverOnly {
                Divider().overlay(Theme.border)
                paperColumn
            }
        }
    }

    private var header: some View {
        HStack {
            Button("Cancelar", action: onCancel)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(AccessibilityID.newNotebookCancel)
            Spacer()
            Text(coverOnly ? "Cambiar portada" : "Nueva libreta").scaledFont(16, weight: .semibold, relativeTo: .headline)
            Spacer()
            Button(coverOnly ? "Aplicar" : "Crear") { onCreate(draft) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(AccessibilityID.newNotebookCreate)
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
    }

    // MARK: Preview + title

    private var previewColumn: some View {
        VStack(spacing: 18) {
            coverPreview
                .accessibilityElement()
                .accessibilityLabel("Vista previa de la portada: \(CoverNames.label(draft.design))")
                .accessibilityIdentifier(AccessibilityID.newNotebookPreview)
            if !coverOnly {
                PaperSwatchView(paper: draft.paper, width: 190)
                    .frame(width: 190, height: 120, alignment: .top)
                    .clipped()
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                    .accessibilityLabel("Vista previa de la primera página: \(draft.template.displayName), \(draft.paperColor.displayName)")
            }
            VStack(alignment: .leading, spacing: 4) {
                if !coverOnly {
                    Text("Título").scaledFont(12, relativeTo: .subheadline).foregroundStyle(Theme.secondaryText)
                    TextField(Titles.untitledNotebook, text: $draft.title)
                        .textFieldStyle(.roundedBorder)
                        .focused($titleFocused)
                        .accessibilityLabel("Título")
                        .accessibilityIdentifier(AccessibilityID.newNotebookTitle)
                }
                Toggle("Mostrar el título en la portada", isOn: $draft.showTitle)
                    .checkboxStyle()
                    .padding(.top, 8)
                    .accessibilityIdentifier(AccessibilityID.newNotebookShowTitle)
            }
            Spacer()
        }
        .padding(24)
        .frame(width: Self.previewColumnWidth)
    }

    private var coverPreview: some View {
        let img = RenderService.coverPreview(draft.cover, title: draft.effectiveTitle, paper: draft.paper, width: 190,
                                             scale: DisplayScale.current, photo: photo)
        return Group {
            if let img { Image(decorative: img, scale: DisplayScale.current) } else { Color.gray }
        }
        .frame(width: 190, height: CoverRenderer.coverSize(for: draft.paper, width: 190).height)
        .shadow(color: .black.opacity(0.25), radius: 9, y: 6)
    }

    // MARK: Covers

    private var coverColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Portada · 16 diseños").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.bottom, 10)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 70), spacing: 12), count: 4), spacing: 14) {
                ForEach(CoverDesign.vectorDesigns, id: \.self) { d in
                    coverChoice(d)
                }
            }
            Text("Color").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.top, 18).padding(.bottom, 10)
            HStack(spacing: 10) {
                colorRow
            }
            // Its own row, never compressed (it shared the colors' row and was squeezed to a sliver on the Mac).
            Button("Foto propia…") { choosePhoto() }
                .buttonStyle(.bordered)
                .fixedSize()
                .padding(.top, 12)
                .accessibilityHint("Usa una imagen como portada")
                .accessibilityIdentifier(AccessibilityID.newNotebookPhoto)
            if let error {
                Text(error).scaledFont(12, relativeTo: .subheadline).foregroundStyle(Theme.danger).padding(.top, 8)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 24)
        .frame(minWidth: Self.coverColumnMinWidth, maxWidth: .infinity)
    }

    private func coverChoice(_ d: CoverDesign) -> some View {
        let selected = draft.design == d || (draft.design.isClassic && d.isClassic && draft.design == d)
        let color = draft.design == d ? draft.coverColor : (d.classicColor ?? CoverRenderer.defaultColor(for: d))
        let cover = CoverSpec(design: d, color: color, showTitle: false)
        let key = "coverChoice|\(d.rawValue)|\(color)"
        let img: CGImage? = {
            if let c = RenderedImageCache.shared.image(key) { return c }
            let i = RenderService.coverPreview(cover, title: "", paper: .default, width: 66, scale: DisplayScale.current)
            if let i { RenderedImageCache.shared.store(i, key) }
            return i
        }()
        return VStack(spacing: 4) {
            Button { draft.select(d) } label: {
                Group {
                    if let img { Image(decorative: img, scale: DisplayScale.current) } else { Color.gray }
                }
                .frame(width: 66, height: 88)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Theme.accent : .clear, lineWidth: 3).padding(-4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CoverNames.label(d))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(AccessibilityID.cover(d.rawValue))
            Text(d.displayName).scaledFont(11, relativeTo: .caption).foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder private var colorRow: some View {
        if draft.design.isClassic {
            let classics = CoverDesign.vectorDesigns.filter(\.isClassic)
            ForEach(Array(classics.enumerated()), id: \.element) { i, d in
                swatch(hex: d.classicColor ?? "#000000", selected: draft.design == d, label: CoverNames.colorName(d), index: i) {
                    draft.select(d)
                }
            }
        } else if draft.design != .photo && draft.design != .none {
            let variants = CoverRenderer.variants(for: draft.design)
            ForEach(Array(variants.enumerated()), id: \.offset) { i, v in
                swatch(hex: v.color, selected: draft.coverColor.uppercased() == v.color.uppercased(), label: v.name, index: i) {
                    draft.coverColor = v.color
                }
            }
        }
    }

    private func swatch(hex: String, selected: Bool, label: String, index: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(Theme.color(hex: hex))
                .frame(width: 30, height: 30)
                .overlay(Circle().stroke(selected ? Theme.accent : .clear, lineWidth: 2).padding(-4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.coverColor(index))
    }

    // MARK: Paper

    private var paperColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Plantilla · \(PaperTemplate.allCases.count)").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.bottom, 10)
            #if os(macOS)
            // The sheet does not scroll on the Mac: the templates do, so color, size and orientation stay in sight.
            ScrollView { templateGrid.padding(4) }
                .frame(minHeight: 180, maxHeight: 470)
                .layoutPriority(1)  // before the trailing spacer
                .padding(-4)
            #else
            templateGrid
            #endif
            Text("Color de hoja").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.top, 20).padding(.bottom, 10)
            HStack(spacing: 14) {
                ForEach(PaperColor.allCases, id: \.self) { c in
                    VStack(spacing: 4) {
                        Button { draft.paperColor = c } label: {
                            Circle()
                                .fill(Color(cgColor: CGDisplayListRenderer.cgColor(PaperPalette.colors(for: c).paper)))
                                .frame(width: 44, height: 44)
                                .overlay(Circle().stroke(Theme.fieldBorder))
                                .overlay(Circle().stroke(draft.paperColor == c ? Theme.accent : .clear, lineWidth: 2).padding(-5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(c.displayName)
                        .accessibilityAddTraits(draft.paperColor == c ? .isSelected : [])
                        .accessibilityIdentifier(AccessibilityID.paperColor(c.rawValue))
                        Text(c.displayName).scaledFont(11, relativeTo: .caption)
                            .foregroundStyle(draft.paperColor == c ? Theme.accent : Theme.secondaryText)
                    }
                }
            }
            Text("Tamaño").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.top, 20).padding(.bottom, 10)
            Picker("Tamaño", selection: $draft.size) {
                ForEach([PaperSize.a4, .letter, .a5, .legal], id: \.self) { s in
                    Text(s.displayName).tag(s).accessibilityIdentifier(AccessibilityID.paperSize(s.rawValue))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Tamaño")
            .frame(width: 280)
            Text("Orientación").scaledFont(13, weight: .semibold, relativeTo: .subheadline).padding(.top, 20).padding(.bottom, 10)
            Picker("Orientación", selection: $draft.orientation) {
                ForEach(PaperOrientation.allCases, id: \.self) { o in
                    Text(o.displayName).tag(o).accessibilityIdentifier(AccessibilityID.orientation(o.rawValue))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Orientación")
            .frame(width: 200)
            Toggle("Línea de margen", isOn: $draft.margin)
                .scaledFont(13, relativeTo: .subheadline)
                .disabled(!PaperChoice.allowsMargin(draft.template))
                .accessibilityHint("Línea vertical a 25 mm del borde izquierdo, en papel rayado")
                .accessibilityIdentifier(AccessibilityID.paperMargin)
                .frame(width: 280, alignment: .leading)
                .padding(.top, 20)
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 24)
        .frame(width: Self.paperColumnWidth)
    }

    private var templateGrid: some View {
        PaperGroupGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), rowSpacing: 12) { templateChoice($0) }
    }

    private func templateChoice(_ t: PaperTemplate) -> some View {
        let selected = draft.template == t
        let paper = PaperSpec(template: t, color: draft.paperColor, size: .a4)
        return VStack(spacing: 4) {
            Button { draft.template = t } label: {
                PaperSwatchView(paper: paper, width: 56)
                    .frame(width: 56, height: 76, alignment: .top)
                    .clipped()
                    .overlay(Rectangle().stroke(Theme.fieldBorder))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? Theme.accent : .clear, lineWidth: 3).padding(-4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(templateLabel(t))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(AccessibilityID.template(t.rawValue))
            Text(t.displayName).scaledFont(11, relativeTo: .caption)
                .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func templateLabel(_ t: PaperTemplate) -> String {
        switch t {
        case .blank: return "Lisa"
        case .ruledNarrow: return "Rayada angosta"
        case .ruledMedium: return "Rayada media"
        case .ruledWide: return "Rayada ancha"
        case .grid5: return "Cuadriculada 5 mm"
        case .grid10: return "Cuadriculada 1 cm"
        case .dots: return "Punteada"
        case .cornell: return "Cornell"
        case .staff: return "Pentagrama"
        case .isometric: return "Isométrica"
        case .flashcards: return "Fichas de estudio"
        case .columns2: return "Dos columnas"
        case .columns3: return "Tres columnas"
        case .legalPad: return "Bloc legal"
        case .calligraphy: return "Caligrafía"
        case .guitarTab: return "Tablatura de guitarra"
        }
    }

    // MARK: Photo cover

    private func choosePhoto() {
        guard let platform, let store else { return }
        Task { @MainActor in
            guard let url = await platform.chooseFiles([.image], multiple: false, prompt: "Elegir foto").first else { return }
            do {
                let asset = try store.importImage(fileURL: url)
                draft.photoAssetId = asset.id
                draft.design = .photo
                draft.coverColor = "#3A3A3C"
                error = nil
                loadPhoto()
            } catch {
                self.error = UserMessage.error(error).text
            }
        }
    }

    private func loadPhoto() {
        guard let id = draft.photoAssetId, let store, let data = try? store.assetData(id),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { photo = nil; return }
        photo = CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}
