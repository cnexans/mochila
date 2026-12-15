import LecturasCore
import SwiftUI

/// Snapshot taken when opening a picker. Rows stay in place while the filter is edited.
struct SubjectIndex {
    let counts: [String: Int]
    private let entries: [(name: String, key: String)]

    init(counts: [String: Int], selected: Set<String>) {
        self.counts = counts
        entries = Set(counts.keys).union(selected).sorted { a, b in
            if selected.contains(a) != selected.contains(b) { return selected.contains(a) }
            return a.localizedStandardCompare(b) == .orderedAscending
        }.map { ($0, TextKey.key($0)) }
    }

    func matches(_ query: String) -> [String] {
        let terms = TextKey.key(query).split(whereSeparator: \.isWhitespace)
        return entries.compactMap { entry in
            terms.allSatisfy { entry.key.contains($0) } ? entry.name : nil
        }
    }
}

struct SubjectPicker: View {
    enum Mode {
        case filter(emptyTitle: String, apply: (Set<String>) -> Void)
        case assign((String) -> Void)
    }

    let mode: Mode
    private let index: SubjectIndex
    @State private var selection: Set<String>
    @State private var query = ""
    @State private var creating = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    init(counts: [String: Int], selected: Set<String>, mode: Mode) {
        self.mode = mode
        self.index = SubjectIndex(counts: counts, selected: selected)
        _selection = State(initialValue: selected)
    }

    private var filtering: Bool {
        if case .filter = mode { return true }
        return false
    }

    var body: some View {
        let results = index.matches(query)
        VStack(spacing: 0) {
            HStack {
                Text(filtering ? "Filtrar por categoría" : "Asignar categoría")
                    .font(AppFont.serif(24, .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30).background(Theme.chip, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Cancelar").keyboardShortcut(.cancelAction)
            }.padding(.leading, 20).padding(.trailing, 10).padding(.top, 10)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.text2)
                TextField("Buscar categoría", text: $query)
                    .textFieldStyle(.plain).autocorrectionDisabled()
                    .accessibilityIdentifier("subjects.search")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.text2)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("Borrar búsqueda")
                }
            }
            .padding(.leading, 14).frame(minHeight: 44)
            .background(Theme.chip, in: RoundedRectangle(cornerRadius: 13))
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
            ScrollView {
                LazyVStack(spacing: 3) {
                    if results.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "bookmark.slash").font(.title)
                            Text(query.isEmpty ? "Todavía no hay categorías" : "Sin coincidencias")
                                .font(.headline)
                        }.foregroundStyle(Theme.text2).padding(.vertical, 30)
                    }
                    ForEach(results, id: \.self) { row($0) }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .id(query)
            Divider().overlay(Theme.border)
            footer.padding(.horizontal, 18).padding(.vertical, 10).background(Theme.surface)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.text).background(Theme.bar)
        #if os(macOS)
        .frame(width: 440, height: 530)
        #else
        .frame(idealWidth: 440, maxWidth: .infinity, idealHeight: 530, maxHeight: .infinity)
        .presentationCompactAdaptation(.sheet)
        #endif
        .alert("Nueva categoría", isPresented: $creating) {
            TextField("Nombre", text: $name)
            Button("Asignar") { assign(TextKey.collapse(name)) }
                .disabled(TextKey.collapse(name).isEmpty || TextKey.key(TextKey.collapse(name)) == TextKey.key("Sin categoría"))
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func assign(_ value: String) {
        if case .assign(let choose) = mode {
            choose(value)
            dismiss()
        }
    }

    private func row(_ title: String) -> some View {
        let checked = selection.contains(title)
        let count = index.counts[title, default: 0]
        let colors: [UInt32] = [0x688bbd, 0xb57553, 0x589885, 0x9375b1, 0xbe6475, 0xb59843]
        let tint = Color(hex: colors[title.utf8.reduce(0) { ($0 + Int($1)) % colors.count }])
        return Button {
            if filtering {
                if !selection.insert(title).inserted { selection.remove(title) }
            } else { assign(title) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: title == "Sin categoría" ? "tray" : "bookmark.fill")
                    .font(.system(size: 16)).foregroundStyle(tint)
                    .frame(width: 32, height: 34)
                    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                Text(title).font(.body.weight(checked ? .semibold : .regular))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(String(count)).monospacedDigit().font(.subheadline).foregroundStyle(Theme.text2)
                if filtering || checked {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 21)).foregroundStyle(checked ? Theme.accent : Theme.text2.opacity(0.55))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(checked ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(count == 1 ? "1 documento" : "\(count) documentos")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    @ViewBuilder private var footer: some View {
        switch mode {
        case .filter(let emptyTitle, let apply):
            HStack {
                if selection.isEmpty {
                    Text(index.counts.count == 1 ? "1 categoría" : "\(index.counts.count) categorías")
                        .font(.subheadline).foregroundStyle(Theme.text2)
                } else {
                    Button("Limpiar") { selection.removeAll(); query = "" }
                        .foregroundStyle(Theme.accentText).frame(minHeight: 44)
                }
                Spacer()
                Button(selection.isEmpty ? emptyTitle : "Aplicar (\(selection.count))") {
                    apply(selection)
                    dismiss()
                }.buttonStyle(AccentButtonStyle(height: 44)).accessibilityIdentifier("subjects.confirm")
            }
        case .assign:
            HStack {
                Button {
                    name = TextKey.collapse(query)
                    creating = true
                } label: {
                    Label("Nueva categoría…", systemImage: "plus").font(.body.weight(.semibold))
                }.frame(minHeight: 44)
                Spacer()
                Button("Sin categoría") { assign("") }.frame(minHeight: 44)
            }.foregroundStyle(Theme.accentText)
        }
    }
}
