import LecturasCore
import SwiftUI

/// The loading batch (docs/SPEC.md «Import pipeline» Batch UI): the list of files with their status on the left and,
/// once books are loaded, the ficha walk on the right («Guardar y siguiente», «Saltar el resto», «Aplicar a los n
/// libros…»).
struct ImportSheet: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @ObservedObject var batch: ImportBatch
    @State private var applyAll = false

    /// Below `Adaptive.importSideBySide` (iPad portrait, narrow windows) the file list is a strip above the walk.
    @State private var listExpanded = false

    var body: some View {
        GeometryReader { g in
            if g.size.width >= Adaptive.importSideBySide {
                HStack(spacing: 0) {
                    list.frame(width: 320)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    walk.frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    strip(maxListHeight: max(120, g.size.height * 0.35))
                    Rectangle().fill(Theme.border).frame(height: 1)
                    walk.frame(maxHeight: .infinity)
                }
            }
        }
        .background(Theme.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.importSheet)
        .adaptiveSheet(width: 980, height: 660)
        .narrowWindowForTests()
        .sheet(isPresented: $applyAll) {
            if let req = model.ficha {
                ApplyToAllSheet(model: model, bookIds: Array(req.bookIds[req.index...])) {
                    applyAll = false
                    model.dismissImport()
                }
            }
        }
    }

    /// The narrow layout's list: title, header and progress on one strip, «Ver archivos» opens the rows below it.
    /// While nothing is loaded yet (no ficha to walk) the rows are shown.
    private func strip(maxListHeight: CGFloat) -> some View {
        let showRows = listExpanded || !(model.ficha?.afterImport ?? false)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(batch.title).font(AppFont.ui(16, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(batch.header).font(AppFont.ui(12.5)).foregroundStyle(Theme.text2).lineLimit(2)
                        .accessibilityIdentifier(AXID.importHeader)
                }
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { listExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text(showRows ? "Ocultar archivos" : "Ver archivos").font(AppFont.ui(13, .medium))
                        Image(systemName: showRows ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: Adaptive.minHit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXID.importToggleList)
                actionButtons
            }
            .padding(.horizontal, 18).padding(.top, 12)
            ProgressView(value: batch.progress).tint(Theme.accent).padding(.horizontal, 18).padding(.vertical, 10)
            if showRows {
                Divider().overlay(Theme.border)
                ScrollView { rows }
                    .frame(maxHeight: min(maxListHeight, CGFloat(batch.rows.count) * 54 + 8))
            }
        }
        .background(Theme.surface)
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(batch.rows) { r in
                HStack(alignment: .top, spacing: 10) {
                    statusIcon(r).frame(width: 18).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.result?.book?.title ?? r.name).font(AppFont.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(2)
                        Text(r.label).font(AppFont.ui(12)).foregroundStyle(r.status == .failed ? Theme.danger : Theme.text2).lineLimit(3)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AXID.importRow(r.id))
            }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        if !batch.finished {
            Button("Cancelar") { batch.cancel() }.buttonStyle(BorderedButtonStyle(height: 34)).disabled(batch.cancelling)
                .accessibilityIdentifier(AXID.importCancel)
        } else if model.ficha?.afterImport != true {
            Button("Listo") { model.dismissImport() }.buttonStyle(AccentButtonStyle(height: 34)).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier(AXID.importDone)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(batch.title).font(AppFont.ui(17, .semibold)).foregroundStyle(Theme.text)
                Text(batch.header).font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
                    .accessibilityIdentifier(AXID.importHeader)
                ProgressView(value: batch.progress).tint(Theme.accent).padding(.top, 4)
            }
            .padding(18)
            Divider().overlay(Theme.border)
            ScrollView { rows }
            Divider().overlay(Theme.border)
            HStack {
                actionButtons
                Spacer()
            }
            .padding(14)
        }
        .background(Theme.surface)
    }

    @ViewBuilder private func statusIcon(_ r: ImportBatch.Row) -> some View {
        switch r.status {
        case .none: Image(systemName: "circle.dotted").foregroundStyle(Theme.text2)
        case .loading?: ProgressView().controlSize(.small)
        case .added?: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
        case .skipped?: Image(systemName: "equal.circle").foregroundStyle(Theme.text2)
        case .rejected?: Image(systemName: "nosign").foregroundStyle(Color.orange)
        case .failed?: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
        case .cancelled?: Image(systemName: "xmark.circle").foregroundStyle(Theme.text2)
        }
    }

    @ViewBuilder private var walk: some View {
        if let req = model.ficha, req.afterImport, let id = req.bookIds[safe: req.index], let book = model.book(id) {
            FichaPane(model: model, ficha: FichaModel(library: model.library, book: book), startEditing: true,
                      header: AnyView(walkHeader(req)), footer: AnyView(walkFooter(req)))
                .id(book.id)
        } else {
            VStack(spacing: 10) {
                if batch.finished {
                    Image(systemName: "books.vertical").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.text2)
                    Text(batch.header).font(AppFont.ui(14)).foregroundStyle(Theme.text2)
                } else {
                    ProgressView()
                    Text("Leyendo los archivos… la ficha de cada libro aparece al terminar.").font(AppFont.ui(13)).foregroundStyle(Theme.text2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func walkHeader(_ req: LibraryModel.FichaRequest) -> some View {
        // One line when it fits, else the hint under the title (never cut).
        ViewThatFits(in: .horizontal) {
            HStack {
                Text("Ficha \(req.index + 1) de \(req.bookIds.count)").font(AppFont.ui(17, .semibold)).fixedSize()
                Spacer(minLength: 16)
                Text(Self.walkHint).font(AppFont.ui(12.5)).foregroundStyle(Theme.text2).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Ficha \(req.index + 1) de \(req.bookIds.count)").font(AppFont.ui(17, .semibold))
                Text(Self.walkHint).font(AppFont.ui(12.5)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static let walkHint = "Revisá los datos: con ellos se nombra el archivo"

    private func walkFooter(_ req: LibraryModel.FichaRequest) -> some View {
        WalkFooter(model: model, req: req, applyAll: $applyAll)
    }
}

/// Footer of the after-loading walk. Saving needs the pane's `FichaModel`: the pane observes `saveRequest`.
private struct WalkFooter: View {
    @ObservedObject var model: LibraryModel
    let req: LibraryModel.FichaRequest
    @Binding var applyAll: Bool

    var body: some View {
        // One row when it fits; else the secondary actions in a row above «Guardar y siguiente» (narrow windows).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                skip
                applyButton
                Spacer(minLength: 10)
                save
            }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 10) {
                    skip
                    applyButton
                    Spacer(minLength: 0)
                }
                save
            }
        }
    }

    private var skip: some View {
        Button("Saltar el resto") { model.dismissImport() }
            .buttonStyle(BorderedButtonStyle())
            .fixedSize()
            .accessibilityIdentifier(AXID.fichaSkip)
    }

    @ViewBuilder private var applyButton: some View {
        if req.bookIds.count - req.index > 1 {
            Button("Aplicar a los \(req.bookIds.count - req.index) libros…") { applyAll = true }
                .buttonStyle(BorderedButtonStyle())
                .fixedSize()
        }
    }

    private var save: some View {
        Button(req.index + 1 < req.bookIds.count ? "Guardar y siguiente" : "Guardar") {
            NotificationCenter.default.post(name: .lecturasFichaSave, object: nil)
        }
        .buttonStyle(AccentButtonStyle())
        .fixedSize()
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(AXID.fichaSave)
    }
}

extension Notification.Name {
    /// «Guardar y siguiente» of the walk: the visible ficha saves and the walk advances.
    static let lecturasFichaSave = Notification.Name("lecturas.ficha.save")
}

/// «Aplicar a los n libros…»: a category and tags for every remaining book of the walk.
struct ApplyToAllSheet: View {
    @ObservedObject var model: LibraryModel
    let bookIds: [String]
    var done: () -> Void
    @State private var category: String?
    @State private var tags = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Aplicar a los \(bookIds.count) libros").font(AppFont.ui(17, .semibold))
            Text("Categoría").font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.text2)
            FlowLayout(spacing: 8) {
                ForEach(model.documentTypes, id: \.category.id) { c in
                    Chip(title: c.category.name, selected: category == c.category.id) {
                        category = category == c.category.id ? nil : c.category.id
                    }
                }
            }
            Text("Etiquetas (separadas por comas)").font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.text2)
            TextField("", text: $tags).textFieldStyle(.roundedBorder)
            HStack {
                Button("Cancelar") { dismiss() }.buttonStyle(BorderedButtonStyle())
                Spacer()
                Button("Aplicar") {
                    let t = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    do {
                        try model.applyToBooks(bookIds, category: category, addTags: t)
                        done()
                    } catch { model.errorMessage = UserFacing.message(error) }
                }
                .buttonStyle(AccentButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(maxWidth: 460)
    }
}
