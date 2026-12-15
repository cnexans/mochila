import LecturasCore
import SwiftUI

struct TopicGallery: View {
    @ObservedObject var model: LibraryModel
    let type: LibraryModel.CategoryChip
    let width: CGFloat
    @State private var selecting = false
    @State private var selection = Set<String>()
    @AppStorage("gallery.pins", store: AppDefaults.store) private var pins = Data()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    private var pinned: Set<String> {
        (try? JSONDecoder().decode(Set<String>.self, from: pins)) ?? []
    }

    private func countLabel(_ count: Int) -> String {
        let name = type.name.lowercased()
        if count == 1 {
            return "1 " + (["libros": "libro", "papers": "paper", "guías": "guía"][name] ?? "documento")
        }
        return String(count) + " " + name
    }

    var body: some View {
        let topics = model.galleryGroups(for: type)
        let q = model.galleryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = topics.keys.filter { name in
            q.isEmpty || name.localizedStandardContains(q) ||
                topics[name]?.contains { $0.title.localizedStandardContains(q) } == true
        }.sorted { a, b in
            let x = topics[a]?.count ?? 0, y = topics[b]?.count ?? 0
            return !model.alphabetical && x != y ? x > y : a.localizedStandardCompare(b) == .orderedAscending
        }
        let saved = pinned
        let fixed = names.filter { saved.contains(type.id + "/" + $0) }
        VStack(spacing: 0) {
            HStack {
                if width > 650 { LogoView(); Text("Lecturas").font(AppFont.serif(22)) }
                Spacer()
                HStack {
                    Button("Biblioteca") { model.galleryType = nil }.padding(.horizontal, 10)
                    Label("Categorías", systemImage: "square.grid.2x2")
                        .padding(9).background(Theme.paper, in: RoundedRectangle(cornerRadius: 9))
                }.padding(3).background(Theme.chip, in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                if width > 650 { Color.clear.frame(width: 130, height: 1) }
            }.padding(12).background(Theme.bar)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(model.categoryChips.filter { $0.count > 0 }) { chip in
                        Button {
                            selection = []
                            model.galleryAnchor = nil
                            model.galleryQuery = ""
                            model.galleryType = chip
                        } label: {
                            HStack {
                                Text(chip.name)
                                Text(String(chip.count)).font(.caption).padding(4)
                                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 5))
                            }.padding(.vertical, 12)
                                .foregroundStyle(type == chip ? Theme.accentText : Theme.text2)
                                .overlay(alignment: .bottom) { if type == chip { Theme.accent.frame(height: 3) } }
                        }
                    }
                }.padding(.horizontal, width > 700 ? 40 : 16)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ViewThatFits(in: .horizontal) {
                            HStack { heading(topics.count).fixedSize(); Spacer(); controls.fixedSize() }
                            VStack(alignment: .leading) { heading(topics.count); controls }
                        }
                        if !model.selectedSubjects.isEmpty {
                            Button("Todas las categorías") { model.showTopics([], in: type) }.foregroundStyle(Theme.accentText)
                        }
                        if names.isEmpty { Text("No hay coincidencias").foregroundStyle(Theme.text2) }
                        if !fixed.isEmpty {
                            Text("Fijadas")
                            grid(fixed, topics, saved)
                            if fixed.count < names.count { Text("Más categorías") }
                        }
                        grid(names.filter { !saved.contains(type.id + "/" + $0) }, topics, saved)
                    }.padding(width > 700 ? 40 : 14)
                }.id(type.id)
                .onAppear { if let name = model.galleryAnchor { proxy.scrollTo(name, anchor: .center) } }
            }
            if selecting && !selection.isEmpty {
                let total = selection.reduce(0) { $0 + (topics[$1]?.count ?? 0) }
                Button("Ver " + countLabel(total)) { model.showTopics(selection, in: type) }
                    .padding().foregroundStyle(.white).background(Theme.accent, in: Capsule()).padding(10)
            }
        }.buttonStyle(.plain).font(AppFont.ui(15, .semibold)).foregroundStyle(Theme.text)
            .background(Color.dynamic(light: 0xf7f7fb, dark: 0x19191f))
    }

    private func heading(_ count: Int) -> some View {
        VStack(alignment: .leading) {
            Text("Categorías de " + type.name.lowercased()).font(AppFont.serif(width > 700 ? 35 : 25))
            Text((count == 1 ? "1 categoría" : "\(count) categorías") + " · " + countLabel(type.count)).font(.subheadline).foregroundStyle(Theme.text2)
        }
    }

    private var controls: some View {
        HStack {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Categoría o título", text: $model.galleryQuery).textFieldStyle(.plain)
                if !model.galleryQuery.isEmpty { Button { model.galleryQuery = "" } label: { Image(systemName: "xmark.circle.fill") } }
            }.frame(maxWidth: 240).padding(10).background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
            Button { model.alphabetical.toggle() } label: {
                Label(model.alphabetical ? "A–Z" : "Más títulos", systemImage: "arrow.up.arrow.down")
                    .labelStyle(.titleAndIcon).fixedSize()
            }.padding(10).background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
            Button {
                selecting.toggle()
                selection = selecting && model.isSelected(type) ? model.selectedSubjects : []
            } label: {
                if width < 560 { Image(systemName: selecting ? "xmark" : "checkmark.circle") }
                else { Text(selecting ? "Cancelar" : "Seleccionar") }
            }.accessibilityLabel(selecting ? "Cancelar" : "Seleccionar")
                .padding(10).background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
        }.font(AppFont.ui(14))
    }

    private func grid(_ names: [String], _ topics: [String: [Book]], _ saved: Set<String>) -> some View {
        let gap: CGFloat = width > 700 ? 20 : 12
        let columns = max(2, Int(width / (width > 700 ? 260 : 210)))
        let w = (width - (width > 700 ? 80 : 28) - CGFloat(columns - 1) * gap) / CGFloat(columns)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: gap) {
            ForEach(names, id: \.self) { name in
                let key = type.id + "/" + name
                let books = topics[name] ?? []
                Button {
                    if selecting {
                        if !selection.insert(name).inserted { selection.remove(name) }
                    } else {
                        model.galleryAnchor = name
                        model.showTopics([name], in: type)
                    }
                } label: {
                    VStack(spacing: 0) {
                        fan(books, name, w)
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name).font(AppFont.ui(w > 195 ? 16 : 14, .semibold)).lineLimit(2, reservesSpace: true)
                                Text(countLabel(books.count)).font(.caption).foregroundStyle(Theme.text2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: selecting ? (selection.contains(name) ? "checkmark.circle.fill" : "circle") : "chevron.right")
                                .foregroundStyle(Theme.accentText)
                        }.padding(12)
                    }.background(Theme.paper).clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }.accessibilityLabel("\(name), \(books.count)")
                    .onHover { hovered = $0 ? name : nil }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            var updated = saved
                            if !updated.insert(key).inserted { updated.remove(key) }
                            if let data = try? JSONEncoder().encode(updated) { pins = data }
                        } label: {
                            Image(systemName: saved.contains(key) ? "pin.fill" : "pin")
                                .foregroundStyle(Theme.accentText).frame(width: 32, height: 32)
                                .background(Theme.paper.opacity(0.92), in: Circle()).padding(6)
                        }.accessibilityLabel((saved.contains(key) ? "Soltar " : "Fijar ") + name)
                    }.id(name)
            }
        }
    }

    private func fan(_ books: [Book], _ name: String, _ w: CGFloat) -> some View {
        let colors: [UInt32] = [0xe4e0f4,0xd7e7f2,0xf2dece,0xd7e9e2,0xf2e8c9,0xf1dadd,0xcedfe6,0xe5e6d7]
        let index = name.utf8.reduce(0) { ($0 + Int($1)) % colors.count }
        return ZStack(alignment: .bottom) {
            Color(hex: colors[index]).opacity(0.75)
            Color.white.opacity(0.22).frame(height: w * 0.08)
            ForEach(Array(books.prefix(3).indices.reversed()), id: \.self) { i in
                let side: CGFloat = i == 0 ? 0 : i == 1 ? -1 : 1
                CoverView(book: books[i], location: model.library.location, width: w * (i == 0 ? 0.32 : 0.27))
                    .rotationEffect(.degrees(Double(side * 11)))
                    .offset(x: side * w * (hovered == name ? 0.25 : 0.21), y: -w * 0.065)
            }
        }.frame(height: w * 0.64).animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hovered == name)
    }
}
