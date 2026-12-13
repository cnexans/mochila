import AppKit
import LibretaCore
import SwiftUI
import UniformTypeIdentifiers

/// Page thumbnails (left column): click goes to the page, ⌘-click / ⇧-click select several (for «Cambiar papel» of
/// the selected pages and deleting), drag to reorder, context menu with the page operations.
struct ThumbnailSidebar: View {
    @Bindable var model: EditorModel
    let app: AppModel
    @State private var dropTarget: String?

    var body: some View {
        VStack(spacing: 0) {
            ThumbnailFilter(model: model).padding(.horizontal, 8).padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ThumbnailCoverTile(model: model, app: app, width: 96)
                        ForEach(model.thumbnailPages, id: \.page.id) { item in
                            thumbnail(item.index, item.page)
                                .id(item.page.id)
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
        let width = 96.0
        let aspect = page.paper.height / max(page.paper.width, 1)
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                PageThumbnailView(pageId: page.id, aspect: aspect, width: width,
                                  version: "\(page.updatedAt).\(page.paper.hashValue).\(model.pageVersions[page.id] ?? 0)",
                                  service: app.thumbnails)
                    .overlay(Rectangle().stroke(current || selected ? Theme.accent : Theme.border, lineWidth: current || selected ? 2 : 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                if page.bookmarked {
                    Image(systemName: "bookmark.fill").font(.system(size: 11)).foregroundStyle(Theme.danger).padding(3)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if dropTarget == page.id {
                    Rectangle().fill(Theme.accent).frame(height: 3).offset(y: -9)
                }
            }
            .overlay {
                // A dragged selection is over this page: dropping moves it here.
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
                .font(.system(size: 11, weight: current ? .semibold : .regular))
                .foregroundStyle(current ? Theme.accent : Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { click(i, page) }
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
        .accessibilityAction { click(i, page) }
        .accessibilityAction(named: "Subir") { model.movePage(from: i, to: i - 1) }
        .accessibilityAction(named: "Bajar") { model.movePage(from: i, to: i + 1) }
    }

    private func click(_ i: Int, _ page: Page) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if model.selectedPageIds.contains(page.id) { model.selectedPageIds.remove(page.id) } else { model.selectedPageIds.insert(page.id) }
            if model.selectedPageIds.count == 1, let cur = model.currentPage { model.selectedPageIds.insert(cur.id) }
            return
        }
        if flags.contains(.shift) {
            let a = min(i, model.currentPageIndex), b = max(i, model.currentPageIndex)
            model.selectedPageIds = Set(model.pages[a...b].map(\.id))
            return
        }
        model.selectedPageIds = []
        model.goToPage(i)
    }

    /// Dragged pages go before `targetId` (the selected pages move together when one of them is dragged).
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
            // Streamed into the chosen file in the background (progress banner with «Cancelar»).
            if let m = await app.exportPDF(notebookId: model.notebook.id, pageIds: ids, suggestedName: name) { model.message = m }
        }
    }
}

/// «Cambiar papel»: template, color, size and orientation for this page, the selected pages or the whole notebook.
/// Content never moves (docs/SPEC.md).
struct PaperSheet: View {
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
        VStack(alignment: .leading, spacing: 14) {
            Text("Cambiar papel").font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 20) {
                PaperSwatchView(paper: preview, width: 150)
                    .frame(width: 150, height: 150 * preview.height / max(preview.width, 1))
                    .overlay(Rectangle().stroke(Theme.fieldBorder))
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                    .accessibilityLabel("Vista previa: \(template.displayName), \(color.displayName)")
                VStack(alignment: .leading, spacing: 12) {
                    Text("Plantilla").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(58), spacing: 8), count: 5), spacing: 8) {
                        ForEach(PaperTemplate.allCases, id: \.self) { t in
                            Button { template = t } label: {
                                VStack(spacing: 2) {
                                    PaperSwatchView(paper: preview.with(template: t), width: 50)
                                        .frame(width: 50, height: 64, alignment: .top).clipped()
                                        .overlay(Rectangle().stroke(template == t ? Theme.accent : Theme.fieldBorder, lineWidth: template == t ? 2 : 1))
                                    Text(t.displayName).font(.system(size: 9.5)).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(t.displayName)
                            .accessibilityAddTraits(template == t ? .isSelected : [])
                            .accessibilityIdentifier(AccessibilityID.paperTemplate(t.rawValue))
                        }
                    }
                    Text("Color").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    HStack(spacing: 10) {
                        ForEach(PaperColor.allCases, id: \.self) { c in
                            Button { color = c } label: {
                                Circle().fill(Color(cgColor: CGDisplayListRenderer.cgColor(PaperPalette.colors(for: c).paper)))
                                    .frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(color == c ? Theme.accent : Theme.fieldBorder, lineWidth: color == c ? 2.5 : 1))
                            }
                            .buttonStyle(.plain)
                            .help(c.displayName)
                            .accessibilityLabel(c.displayName)
                            .accessibilityAddTraits(color == c ? .isSelected : [])
                            .accessibilityIdentifier(AccessibilityID.paperColorOption(c.rawValue))
                        }
                    }
                    HStack {
                        Picker("Tamaño", selection: $size) {
                            ForEach(PaperSize.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 200)
                        Picker("Orientación", selection: $orientation) {
                            ForEach(PaperOrientation.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                    Toggle("Línea de margen", isOn: $margin)
                        .disabled(!PaperChoice.allowsMargin(template))
                        .help("Línea vertical a 25 mm del borde izquierdo (papel rayado)")
                        .accessibilityIdentifier(AccessibilityID.paperMargin)
                }
            }
            Picker("Aplicar a", selection: $scope) {
                ForEach(availableScopes) { s in Text(s.displayName).tag(s).accessibilityIdentifier(AccessibilityID.paperScope(s.rawValue)) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("paper.scope")
            Text("El contenido de las páginas no se mueve.").font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Aplicar") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AccessibilityID.paperApply)
            }
        }
        .padding(22)
        .frame(width: 640)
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

/// «Recortar»: trims each edge of an image (percent of the original), with a live preview.
struct CropSheet: View {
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
        VStack(alignment: .leading, spacing: 14) {
            Text("Recortar imagen").font(.title3.weight(.semibold))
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
            .frame(width: 440, height: 300)
            .background(Theme.desk)
            .accessibilityHidden(true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                edge("Izquierda", "left", $left, other: right)
                edge("Derecha", "right", $right, other: left)
                edge("Arriba", "top", $top, other: bottom)
                edge("Abajo", "bottom", $bottom, other: top)
            }
            HStack {
                Button("Quitar recorte") { left = 0; top = 0; right = 0; bottom = 0 }
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Recortar") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AccessibilityID.cropApply)
            }
        }
        .padding(22)
        .frame(width: 490)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.cropSheet)
        .onAppear(perform: load)
    }

    private func edge(_ label: String, _ id: String, _ value: Binding<Double>, other: Double) -> some View {
        GridRow {
            Text(label).frame(width: 70, alignment: .leading)
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min($0, 0.95 - other) }), in: 0...0.95)
                .frame(width: 300)
                .accessibilityLabel("Recorte \(label.lowercased())")
                .accessibilityIdentifier(AccessibilityID.cropInset(id))
            Text("\(Int((value.wrappedValue * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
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

/// Lasso «Convertir a texto»: shows what was recognized (editable) before it replaces the ink.
struct ConversionSheet: View {
    @Bindable var model: EditorModel
    let conversion: InkConversion
    @State private var text = ""
    @State private var keepInk = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Convertir a texto").font(.title3.weight(.semibold))
            if model.conversion?.recognizing ?? conversion.recognizing {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Reconociendo la escritura…") }
                    .frame(width: 420, height: 120)
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 14))
                    .frame(width: 420, height: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.fieldBorder))
                    .accessibilityLabel("Texto reconocido")
                    .accessibilityIdentifier("convert.text")
                Toggle("Mantener la tinta y añadir el texto debajo", isOn: $keepInk)
            }
            HStack {
                Spacer()
                Button("Cancelar") { model.conversion = nil }.keyboardShortcut(.cancelAction)
                Button("Convertir") {
                    model.replaceInkWithText(pageId: conversion.pageId, strokeIds: conversion.strokeIds, text: text, keepInk: keepInk)
                    model.conversion = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("convert.apply")
            }
        }
        .padding(22)
        .onChange(of: model.conversion?.text) { _, t in if let t, text.isEmpty { text = t } }
        .onAppear { if let t = model.conversion?.text, !t.isEmpty { text = t } }
    }
}
