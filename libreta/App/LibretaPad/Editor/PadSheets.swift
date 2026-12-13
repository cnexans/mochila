import ImageIO
import LibretaCore
import SwiftUI

// MARK: - Thumbnails rail

/// Page thumbnails (left rail, docs/mockups/Main): the cover on top («Portada»), then the pages. Tap goes to the
/// page; «Seleccionar» picks several (for «Cambiar papel» and deleting); drag reorders; long press opens the page
/// operations.
struct PadThumbnailRail: View {
    @Bindable var model: EditorModel
    let app: AppModel
    @State private var selecting = false
    @State private var dropTarget: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ThumbnailFilter(model: model).padding(.horizontal, 8)
                        ThumbnailCoverTile(model: model, app: app, width: 84)
                        ForEach(model.thumbnailPages, id: \.page.id) { item in
                            thumbnail(item.index, item.page).id(item.page.id)
                        }
                        if model.thumbnailPages.isEmpty {
                            Text("Ninguna página marcada").font(.caption).foregroundStyle(Theme.secondaryText).padding(.top, 20)
                        }
                        // Dropping here moves the pages after the last one.
                        ThumbnailEndDrop(model: model)
                    }
                    .padding(.vertical, 14)
                }
                .onChange(of: model.currentPageIndex) { _, i in
                    guard model.pages.indices.contains(i) else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(model.pages[i].id, anchor: .center) }
                }
                // A notebook that opens at a page other than the first (a package received from Lecturas, a search
                // result, the last page read) shows that page's thumbnail too, not the top of the list.
                .onAppear { scrollToCurrent(proxy) }
                .onChange(of: ObjectIdentifier(model)) { scrollToCurrent(proxy) }
                // Where a selection dragged out of the canvas can be dropped (`EditorModel.selectionDropTarget`).
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.thumbnailArea = $0 }
                .onDisappear { model.thumbnailArea = .zero }
            }
            Divider().overlay(Theme.border)
            HStack {
                // Review round 5: a 44 pt target (it was the word's 73 × 16 pt); at accessibility text sizes the
                // 128 pt rail cut the word to «Seleccio…», so it becomes an icon there (labeled).
                Button {
                    selecting.toggle()
                    if !selecting { model.selectedPageIds = [] }
                } label: {
                    Group {
                        if typeSize.isAccessibilitySize {
                            Image(systemName: selecting ? "checkmark.circle.fill" : "checkmark.circle").imageScale(.large)
                        } else {
                            Text(selecting ? "Listo" : "Seleccionar").lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 8)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(selecting ? "Listo" : "Seleccionar")
                .accessibilityHint(selecting ? "Termina de seleccionar páginas" : "Permite elegir varias páginas")
                .accessibilityIdentifier(PadAccessibilityID.thumbnailsSelect)
                if selecting && !model.selectedPageIds.isEmpty {
                    Menu {
                        Button("Cambiar papel…") { model.paperSheetPageId = targets.first }
                        Button("Exportar como PDF…") { exportPages(targets) }
                        Button("Eliminar \(targets.count == 1 ? "página" : "\(targets.count) páginas")", role: .destructive) {
                            model.deletePages(targets)
                            model.selectedPageIds = []
                        }
                        .disabled(targets.count >= model.pages.count)
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Acciones de las páginas seleccionadas")
                }
            }
            .frame(minHeight: 48)
        }
        .background(Theme.sidebar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Miniaturas de páginas")
        .accessibilityIdentifier(AccessibilityID.thumbnails)
    }

    /// Brings the current page's thumbnail into view without animation (once the lazy list has laid out).
    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        let i = model.currentPageIndex
        guard i > 0, model.pages.indices.contains(i) else { return }
        let id = model.pages[i].id
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
    }

    private func thumbnail(_ i: Int, _ page: Page) -> some View {
        let current = i == model.currentPageIndex
        let selected = model.selectedPageIds.contains(page.id)
        let width = 84.0
        let aspect = page.paper.height / max(page.paper.width, 1)
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                PageThumbnailView(pageId: page.id, aspect: aspect, width: width,
                                  version: "\(page.updatedAt).\(page.paper.hashValue).\(model.pageVersions[page.id] ?? 0)",
                                  service: app.thumbnails)
                    .overlay(Rectangle().stroke(current || selected ? Theme.accent : Theme.border, lineWidth: current || selected ? 2 : 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                        .background(Circle().fill(.white))
                        .padding(4)
                        .accessibilityHidden(true)
                } else if page.bookmarked {
                    Image(systemName: "bookmark.fill").font(.system(size: 11)).foregroundStyle(Theme.danger).padding(3)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if dropTarget == page.id { Rectangle().fill(Theme.accent).frame(height: 3).offset(y: -9) }
            }
            .overlay {
                // A dragged selection is over this page: lifting the finger moves it here.
                if model.selectionDropPageId == page.id {
                    Rectangle().stroke(Theme.accent, lineWidth: 3)
                        .background(Theme.accent.opacity(0.12))
                        .overlay(Text("Mover aquí").font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 4).background(Theme.sidebar.opacity(0.9)))
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.thumbnailFrames[page.id] = $0 }
            .onDisappear { model.thumbnailFrames[page.id] = nil }
            Text("\(i + 1)")
                .scaledFont(12, weight: current ? .semibold : .regular, relativeTo: .subheadline)
                // Round 5: stronger than the secondary gray. The cell says «Página n» to VoiceOver; the bare number
                // was a second element spanning the whole cell, thumbnail included (the contrast audit failed it).
                // The current page is marked by its blue frame and a semibold number (blue failed the audit too).
                .foregroundStyle(Theme.primaryText)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { tap(i, page) }
        .draggable("libreta-page:\(page.id)") {
            PageThumbnailView(pageId: page.id, aspect: aspect, width: 72, version: "\(page.updatedAt)", service: app.thumbnails)
        }
        .dropDestination(for: String.self) { items, _ in
            dropTarget = nil
            let ids = items.compactMap { $0.hasPrefix("libreta-page:") ? String($0.dropFirst(13)) : nil }
            guard !ids.isEmpty else { return false }
            drop(ids, before: page.id)
            return true
        } isTargeted: { on in
            dropTarget = on ? page.id : (dropTarget == page.id ? nil : dropTarget)
        }
        .contextMenu { menu(page) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Página \(i + 1)\(page.bookmarked ? ", con marcador" : "")\(selected ? ", seleccionada" : "")")
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(AccessibilityID.thumbnail(i + 1))
        .accessibilityAction { tap(i, page) }
        .accessibilityAction(named: "Subir") { model.movePage(from: i, to: i - 1) }
        .accessibilityAction(named: "Bajar") { model.movePage(from: i, to: i + 1) }
    }

    private func tap(_ i: Int, _ page: Page) {
        if selecting {
            if model.selectedPageIds.contains(page.id) { model.selectedPageIds.remove(page.id) } else { model.selectedPageIds.insert(page.id) }
            return
        }
        model.selectedPageIds = []
        model.goToPage(i)
    }

    private func drop(_ ids: [String], before targetId: String) { model.dropPages(ids, before: targetId) }

    private var targets: [String] {
        model.pages.map(\.id).filter { model.selectedPageIds.contains($0) }
    }

    @ViewBuilder
    private func menu(_ page: Page) -> some View {
        let ids = model.selectedPageIds.contains(page.id) && targets.count > 1 ? targets : [page.id]
        Button("Añadir página después") { model.addPage(after: page.id) }
        Button("Duplicar página") { model.duplicatePage(page.id) }
        Button(page.bookmarked ? "Quitar marcador" : "Añadir marcador") { model.toggleBookmark(page.id) }
        Button(ids.count > 1 ? "Cambiar papel de \(ids.count) páginas…" : "Cambiar papel…") {
            if ids.count == 1 { model.selectedPageIds = [] }
            model.paperSheetPageId = page.id
        }
        Button("Exportar como PDF…") { exportPages(ids) }
        Divider()
        Button(ids.count > 1 ? "Eliminar \(ids.count) páginas" : "Eliminar página", role: .destructive) {
            model.deletePages(ids)
            model.selectedPageIds = []
        }
        .disabled(ids.count >= model.pages.count)
    }

    private func exportPages(_ ids: [String]) {
        model.commitTextIfNeeded()
        let name = LibraryModel.fileName(model.notebook.title + (ids.count == 1 ? " — página" : " — páginas"), ext: "pdf")
        Task { @MainActor in
            // Written in the background (progress banner with «Cancelar»), then shared.
            if let m = await app.exportPDFAndShare(notebookId: model.notebook.id, pageIds: ids, name: name) { model.message = m }
        }
    }
}

// MARK: - Selection menu

/// The floating menu over a lasso selection (docs/mockups/Main): Color, Grosor, Copiar, Cortar, Duplicar,
/// Convertir a texto, Captura, Eliminar — plus Recortar / Girar for an image and Editar for a text box.
struct PadSelectionMenu: View {
    let model: EditorModel
    let app: AppModel
    let state: PadEditorState
    @State private var colorShown = false
    @State private var widthShown = false
    @State private var width = 2.0

    private var single: Element? {
        let els = model.selectedElements
        return els.count == 1 ? els.first : nil
    }

    private var hasStrokes: Bool { model.selectedElements.contains { $0.kind == .stroke } }

    var body: some View {
        HStack(spacing: 0) {
            item("Color", id: "color") { colorShown = true }
                .popover(isPresented: $colorShown) {
                    PaletteView(tools: model.tools) { hex in model.recolorSelection(hex); colorShown = false }
                }
            if hasStrokes {
                item("Grosor", id: "width") {
                    width = model.selectedElements.compactMap { e -> Double? in
                        if case .stroke(let s, _) = e.content { return s.width } else { return nil }
                    }.first ?? 2
                    widthShown = true
                }
                .popover(isPresented: $widthShown) {
                    VStack(alignment: .leading) {
                        Text("Grosor").font(.headline)
                        Slider(value: $width, in: InkGeometry.widthSliderRange) { editing in
                            if !editing { model.rewidthSelection((width * 10).rounded() / 10) }
                        }
                        .frame(width: 240)
                        .accessibilityLabel("Grosor")
                        Text(ContextualToolRow.points(width)).font(.caption)
                    }
                    .padding(16)
                }
            }
            item("Copiar", id: "copy") { state.canvas?.copySelection() }
            item("Cortar", id: "cut") { state.canvas?.cutSelection() }
            item("Duplicar", id: "duplicate") { model.duplicateSelection() }
            if let e = single, case .text = e.content {
                item("Editar", id: "editText") {
                    if let i = model.pageIndex(e.pageId) { state.canvas?.beginTextEditing(elementId: e.id, pageIndex: i) }
                }
            }
            if let e = single, case .image = e.content {
                item("Recortar…", id: "crop") { model.cropTarget = CropTarget(pageId: e.pageId, elementId: e.id) }
                item("Girar", id: "rotate") { model.rotateSelection(degrees: 90) }
            }
            if model.selectionHasHandwriting {
                item("Convertir a texto", id: "convert", color: Theme.accent, bold: true) { model.convertSelectionToText() }
            }
            item("Captura", id: "capture") {
                if let png = model.selectionPNG() {
                    app.platform?.writePasteboard(elements: nil, png: png, text: nil)
                    model.message = .notice("Captura copiada como imagen")
                }
            }
            item("Eliminar", id: "delete", color: Theme.danger) { model.deleteSelection() }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card).shadow(color: .black.opacity(0.18), radius: 10, y: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selección")
        .accessibilityIdentifier(AccessibilityID.selectionMenu)
    }

    private func item(_ title: String, id: String, color: Color? = nil, bold: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .scaledFont(15, weight: bold ? .semibold : .medium, relativeTo: .headline)
                .foregroundStyle(color ?? Theme.primaryText)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(AccessibilityID.selectionAction(id))
    }
}

// MARK: - Paper

/// «Cambiar papel»: template, color, size and orientation for this page, the selected pages or the whole notebook.
/// Content never moves (docs/SPEC.md).
struct PadPaperSheet: View {
    let model: EditorModel
    let pageId: String
    @Environment(\.dismiss) private var dismiss
    @State private var template: PaperTemplate = .ruledMedium
    @State private var color: PaperColor = .organic
    @State private var size: PaperSize = .a4
    @State private var orientation: PaperOrientation = .portrait
    @State private var margin = false
    @State private var scope: PaperScope = .page
    @State private var loaded = false

    private var original: PaperSpec { model.page(pageId)?.paper ?? model.notebook.defaultPaper }
    private var preview: PaperSpec {
        PaperSpec(template: template, color: color, size: size, orientation: orientation,
                  margin: margin && PaperChoice.allowsMargin(template))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 20) {
                        PaperSwatchView(paper: preview, width: 150)
                            .frame(width: 150, height: 150 * preview.height / max(preview.width, 1))
                            .overlay(Rectangle().stroke(Theme.fieldBorder))
                            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                            .accessibilityLabel("Vista previa: \(template.displayName), \(color.displayName)")
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Plantilla").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 8), count: 5), spacing: 8) {
                                ForEach(PaperTemplate.allCases, id: \.self) { t in
                                    Button { template = t } label: {
                                        VStack(spacing: 2) {
                                            PaperSwatchView(paper: preview.with(template: t), width: 56)
                                                .frame(width: 56, height: 72, alignment: .top).clipped()
                                                .overlay(Rectangle().stroke(template == t ? Theme.accent : Theme.fieldBorder,
                                                                            lineWidth: template == t ? 2 : 1))
                                            Text(t.displayName).scaledFont(10, relativeTo: .caption).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(t.displayName)
                                    .accessibilityAddTraits(template == t ? .isSelected : [])
                                    .accessibilityIdentifier(AccessibilityID.paperTemplate(t.rawValue))
                                }
                            }
                            Text("Color").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                            HStack(spacing: 12) {
                                ForEach(PaperColor.allCases, id: \.self) { c in
                                    Button { color = c } label: {
                                        Circle().fill(Color(cgColor: CGDisplayListRenderer.cgColor(PaperPalette.colors(for: c).paper)))
                                            .frame(width: 32, height: 32)
                                            .overlay(Circle().stroke(color == c ? Theme.accent : Theme.fieldBorder, lineWidth: color == c ? 2.5 : 1))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(c.displayName)
                                    .accessibilityAddTraits(color == c ? .isSelected : [])
                                    .accessibilityIdentifier(AccessibilityID.paperColorOption(c.rawValue))
                                }
                            }
                            HStack {
                                Picker("Tamaño", selection: $size) {
                                    ForEach(PaperSize.allCases, id: \.self) { Text($0.displayName).tag($0) }
                                }
                                Picker("Orientación", selection: $orientation) {
                                    ForEach(PaperOrientation.allCases, id: \.self) { Text($0.displayName).tag($0) }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 220)
                            }
                            Toggle("Línea de margen", isOn: $margin)
                                .disabled(!PaperChoice.allowsMargin(template))
                                .accessibilityHint("Línea vertical a 25 mm del borde izquierdo, en papel rayado")
                                .accessibilityIdentifier(AccessibilityID.paperMargin)
                        }
                    }
                    Picker("Aplicar a", selection: $scope) {
                        ForEach(availableScopes) { s in Text(s.displayName).tag(s).accessibilityIdentifier(AccessibilityID.paperScope(s.rawValue)) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("paper.scope")
                    Text("El contenido de las páginas no se mueve.").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .padding(22)
            }
            .navigationTitle("Cambiar papel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") { apply() }.accessibilityIdentifier(AccessibilityID.paperApply)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.paperSheet)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let p = original
            template = p.template; color = p.color; size = p.size; orientation = p.orientation; margin = p.margin
            if model.selectedPageIds.count > 1 { scope = .selected }
        }
    }

    private var availableScopes: [PaperScope] {
        model.selectedPageIds.count > 1 ? PaperScope.allCases : [.page, .all]
    }

    private func apply() {
        let change = PaperChoice.change(from: original, template: template, color: color, size: size,
                                        orientation: orientation, margin: margin, scope: scope)
        if change != PaperChange() { model.setPaper(change, scope: scope, pageId: pageId) }
        dismiss()
    }
}

// MARK: - Crop

/// «Recortar»: trims each edge of an image (percent of the original), with a live preview.
struct PadCropSheet: View {
    let model: EditorModel
    let target: CropTarget
    @Environment(\.dismiss) private var dismiss
    @State private var left = 0.0
    @State private var top = 0.0
    @State private var right = 0.0
    @State private var bottom = 0.0
    @State private var image: CGImage?
    @State private var pixels = Size(width: 1, height: 1)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                ZStack {
                    if let image {
                        GeometryReader { geo in
                            let fit = min(geo.size.width / pixels.width, geo.size.height / pixels.height)
                            let w = pixels.width * fit, h = pixels.height * fit
                            ZStack(alignment: .topLeading) {
                                Image(decorative: image, scale: 1).resizable().frame(width: w, height: h).opacity(0.35)
                                Image(decorative: image, scale: 1).resizable().frame(width: w, height: h)
                                    .mask(alignment: .topLeading) {
                                        Rectangle()
                                            .frame(width: w * (1 - left - right), height: h * (1 - top - bottom))
                                            .offset(x: w * left, y: h * top)
                                    }
                                Rectangle().stroke(Theme.accent, lineWidth: 2)
                                    .frame(width: w * (1 - left - right), height: h * (1 - top - bottom))
                                    .offset(x: w * left, y: h * top)
                            }
                            .frame(width: w, height: h)
                            .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        }
                    } else {
                        ProgressView()
                    }
                }
                .frame(height: 320)
                .frame(maxWidth: .infinity)
                .background(Theme.desk)
                .accessibilityHidden(true)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    edge("Izquierda", "left", $left, other: right)
                    edge("Derecha", "right", $right, other: left)
                    edge("Arriba", "top", $top, other: bottom)
                    edge("Abajo", "bottom", $bottom, other: top)
                }
                Button("Quitar recorte") { left = 0; top = 0; right = 0; bottom = 0 }
                Spacer(minLength: 0)
            }
            .padding(22)
            .navigationTitle("Recortar imagen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Recortar") { apply() }.accessibilityIdentifier(AccessibilityID.cropApply)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.cropSheet)
        .onAppear(perform: load)
    }

    private func edge(_ label: String, _ id: String, _ value: Binding<Double>, other: Double) -> some View {
        GridRow {
            Text(label).frame(width: 80, alignment: .leading)
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min($0, 0.95 - other) }), in: 0...0.95)
                .accessibilityLabel("Recorte \(label.lowercased())")
                .accessibilityIdentifier(AccessibilityID.cropInset(id))
            Text("\(Int((value.wrappedValue * 100).rounded())) %").monospacedDigit().frame(width: 50, alignment: .trailing)
        }
    }

    private func load() {
        guard let e = model.element(target.elementId, pageId: target.pageId), case .image(let img) = e.content,
              let px = model.imagePixelSize(img.assetId), let data = try? model.store.assetData(img.assetId),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1200,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        pixels = px
        if let c = img.crop {
            left = c.x / px.width; top = c.y / px.height
            right = max(0, 1 - (c.x + c.w) / px.width); bottom = max(0, 1 - (c.y + c.h) / px.height)
        }
    }

    private func apply() {
        let w = pixels.width, h = pixels.height
        let crop = Rect(x: (left * w).rounded(), y: (top * h).rounded(),
                        w: max(1, ((1 - left - right) * w).rounded()), h: max(1, ((1 - top - bottom) * h).rounded()))
        model.cropImage(target.elementId, pageId: target.pageId, crop: crop)
        dismiss()
    }
}

// MARK: - Convert to text

/// Lasso «Convertir a texto»: shows what was recognized (editable) before it replaces the ink.
struct PadConversionSheet: View {
    @Bindable var model: EditorModel
    let conversion: InkConversion
    @State private var text = ""
    @State private var keepInk = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if model.conversion?.recognizing ?? conversion.recognizing {
                    HStack(spacing: 10) { ProgressView(); Text("Reconociendo la escritura…") }
                        .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    TextEditor(text: $text)
                        .font(.body)
                        .frame(minHeight: 160)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.fieldBorder))
                        .accessibilityLabel("Texto reconocido")
                        .accessibilityIdentifier("convert.text")
                    Toggle("Mantener la tinta y añadir el texto debajo", isOn: $keepInk)
                }
                Spacer(minLength: 0)
            }
            .padding(22)
            .navigationTitle("Convertir a texto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { model.conversion = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Convertir") {
                        model.replaceInkWithText(pageId: conversion.pageId, strokeIds: conversion.strokeIds, text: text, keepInk: keepInk)
                        model.conversion = nil
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("convert.apply")
                }
            }
        }
        .presentationDetents([.medium])
        .onChange(of: model.conversion?.text) { _, t in if let t, text.isEmpty { text = t } }
        .onAppear { if let t = model.conversion?.text, !t.isEmpty { text = t } }
    }
}

// MARK: - Add page

/// «Añadir página»: a template picker (the new page goes after the current one).
struct PadAddPagePopover: View {
    let model: EditorModel
    var onDone: () -> Void

    var body: some View {
        let base = model.currentPage.map { $0.background == .none ? $0.paper : model.notebook.defaultPaper } ?? model.notebook.defaultPaper
        VStack(alignment: .leading, spacing: 12) {
            Text("Añadir página").font(.headline)
            Button("Igual que la actual") { model.addPage(); onDone() }
                .accessibilityIdentifier("addPage.same")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 10), count: 5), spacing: 12) {
                ForEach(PaperTemplate.allCases, id: \.self) { t in
                    let paper = base.with(template: t)
                    Button {
                        model.addPage(paper: paper)
                        onDone()
                    } label: {
                        VStack(spacing: 3) {
                            PaperSwatchView(paper: paper, width: 56).frame(width: 56, height: 74, alignment: .top).clipped()
                                .overlay(Rectangle().stroke(Theme.fieldBorder))
                            Text(t.displayName).scaledFont(10.5, relativeTo: .caption).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Página \(t.displayName)")
                    .accessibilityIdentifier("addPage.\(t.rawValue)")
                }
            }
        }
        .padding(16)
    }
}
