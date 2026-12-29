import LecturasCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// «Estante» (docs/SPEC.md «Library UI» Estante; mockups Estante, EstanteTarjeta): the library as a bookcase. The core
/// decides where every book goes (`ShelfLayout.rows`, through `LibraryModel.shelfRows`); this view draws the wood, the
/// generated spines, the piles and the face-out covers at those positions. A tap opens the book's card
/// (`ShelfCardOverlay`, drawn by `LibraryScreen` over the whole window).
struct ShelfView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel

    /// Free space above the tallest book of a row.
    static let headroom: CGFloat = 15
    static let boardHeight: CGFloat = 28

    /// The bookcase's margin and wooden frame at a window `width`, and the width left for its rows (whole points).
    static func geometry(width: CGFloat) -> (margin: CGFloat, frame: CGFloat, row: CGFloat) {
        let compact = width < 600
        let margin: CGFloat = compact ? 10 : 20
        let frame: CGFloat = compact ? 6 : 8
        return (margin, frame, max((width - 2 * margin - 2 * frame).rounded(.down), 0))
    }

    var body: some View {
        GeometryReader { geo in
            let g = Self.geometry(width: geo.size.width)
            let metrics = ShelfLayout.Metrics.forWidth(Double(g.row))
            let rows = model.shelfRows(width: g.row)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            ShelfRowView(model: model, row: row, metrics: metrics, width: g.row)
                                .id(row.id)
                        }
                    }
                    .frame(width: g.row)
                    .background(ShelfWood.back)
                    .padding(g.frame)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShelfWood.frame))
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 8)
                    .padding(.horizontal, g.margin)
                    .padding(.vertical, 14)
                    // Spines keep their size: their text is fitted to them, and the card carries the readable text.
                    .dynamicTypeSize(.large)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Estante")
                    .accessibilityIdentifier(AXID.shelf)
                }
                .onChange(of: model.focusedId) { _, id in
                    guard let id, let row = rows.first(where: { r in r.entries.contains { $0.id == id } }) else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(row.id) }
                }
            }
        }
    }
}

/// The colors of the bookcase. The wood stays dark in both appearances, like the mockups.
enum ShelfWood {
    static let back = Color(hex: 0x33241B)
    static let frame = Color(hex: 0x4B3426)
    static let board = Color(hex: 0x5B4031)
    static let boardEdge = Color(hex: 0x7A5A45)
    static let label = Color(hex: 0xF3E7D3)
}

/// One row of books and the board they stand on.
struct ShelfRowView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    let row: LibraryModel.ShelfRow
    let metrics: ShelfLayout.Metrics
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                ForEach(row.entries) { entry in
                    book(entry)
                }
            }
            .frame(width: width, height: CGFloat(metrics.rowHeight) + ShelfView.headroom, alignment: .bottomLeading)
            .background(alignment: .top) {
                // The shadow of the board above.
                LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18)
                    .accessibilityHidden(true)
            }
            board
        }
    }

    private var board: some View {
        ZStack(alignment: .leading) {
            ShelfWood.board
            Rectangle().fill(ShelfWood.boardEdge).frame(height: 1).frame(maxHeight: .infinity, alignment: .top)
            if let label = row.label {
                Text(label)
                    .font(.custom("InterVariable", fixedSize: 11).weight(.semibold))
                    .tracking(1)
                    .foregroundStyle(ShelfWood.label)
                    .lineLimit(1)
                    .padding(.horizontal, CGFloat(metrics.padding))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(width: width, height: ShelfView.boardHeight)
        .shadow(color: .black.opacity(0.4), radius: 4, y: 4)
        .zIndex(1)
    }

    private func book(_ entry: LibraryModel.ShelfEntry) -> some View {
        let b = entry.book
        let selected = model.focusedId == b.id
        return ShelfBookView(entry: entry, featured: row.featured, location: model.library.location, selected: selected)
            .offset(x: CGFloat(entry.item.x), y: -CGFloat(entry.item.y))
            .onTapGesture { model.openShelfCard(b.id) }
            .contextMenu {
                Button("Leer") { read(b) }
                Button("Ficha") { model.ficha = LibraryModel.FichaRequest(bookIds: [b.id], index: 0, afterImport: false) }
                Divider()
                Button("Eliminar…", role: .destructive) { model.delete([b.id]) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(FocusCarousel.accessibilityLabel(b))
            .accessibilityHint("Abre la tarjeta del libro")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.openShelfCard(b.id) }
            .accessibilityAction(named: Text("Leer")) { read(b) }
            .accessibilityIdentifier(AXID.shelfItem(b.id))
    }

    private func read(_ b: Book) {
        PerfMarks.readTapped = Date()
        app.openReader(b.id)
    }
}

/// One book as the core placed it: an upright or leaning spine, a spine lying in a pile, or a cover face out.
struct ShelfBookView: View {
    let entry: LibraryModel.ShelfEntry
    var featured: Bool
    let location: LecturasLocation
    var selected: Bool

    private var item: ShelfLayout.Item { entry.item }
    private var w: CGFloat { CGFloat(item.width) }
    private var h: CGFloat { CGFloat(item.height) }
    private var ink: Color { Color(hexString: item.ink) ?? .white }
    private var fill: Color { Color(hexString: item.background) ?? Theme.chip }

    var body: some View {
        Group {
            switch item.placement {
            case .standing: upright
            case .leaning: upright.rotationEffect(.degrees(ShelfLayout.leanDegrees), anchor: .bottomLeading)
            case .stacked: flat
            case .faceOut: face
            }
        }
        .contentShape(Rectangle())
    }

    /// The first author's surname, for the foot of the spine.
    static func surname(_ author: String) -> String {
        let first = AuthorList.split(author).first ?? author
        return first.split(separator: " ").last.map(String.init) ?? ""
    }

    private var titleFont: Font { .custom("STIXTwoText", fixedSize: w < 28 ? 11.5 : 13).weight(.medium) }

    private var upright: some View {
        let top: CGFloat = item.band == 1 ? 6 : item.band == 2 ? 14 : 0
        let bottom: CGFloat = item.band == 1 ? 6 : 0
        let length = max(h - top - bottom, 0)
        let surname = item.showsAuthor ? Self.surname(entry.book.author) : ""
        return VStack(spacing: 0) {
            Rectangle().fill(item.band == 2 ? Color.black.opacity(0.28) : Color.white.opacity(0.28)).frame(height: top)
            // The text is laid out along the spine and turned a quarter: it reads from the top down.
            Color.clear
                .frame(width: w, height: length)
                .overlay {
                    HStack(spacing: 6) {
                        Text(entry.book.title).font(titleFont).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        if !surname.isEmpty {
                            Text(surname.uppercased())
                                .font(.custom("InterVariable", fixedSize: 8.5).weight(.semibold))
                                .tracking(0.7)
                                .lineLimit(1)
                                .frame(maxWidth: 64, alignment: .trailing)
                                .layoutPriority(1)
                        }
                    }
                    .foregroundStyle(ink)
                    .padding(.horizontal, 8)
                    .frame(width: length, height: w)
                    .rotationEffect(.degrees(90))
                }
            Rectangle().fill(Color.white.opacity(0.28)).frame(height: bottom)
        }
        .frame(width: w, height: h)
        .background(fill)
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.14)).frame(width: 2) }
        .overlay(alignment: .trailing) {
            LinearGradient(colors: [.clear, .black.opacity(0.28)], startPoint: .leading, endPoint: .trailing).frame(width: 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay { if selected { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white, lineWidth: 2) } }
    }

    private var flat: some View {
        Text(entry.book.title)
            .font(.custom("STIXTwoText", fixedSize: 11.5).weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(width: w, height: h, alignment: .leading)
            .background(fill)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.14)).frame(height: 2) }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.28)], startPoint: .top, endPoint: .bottom).frame(height: 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay { if selected { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white, lineWidth: 2) } }
    }

    private var face: some View {
        CoverView(book: entry.book, location: location, width: w)
            .overlay(alignment: .bottom) {
                if featured, let p = entry.book.progress {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.35))
                        Capsule().fill(Color.white).frame(width: max(4, (w - 16) * CGFloat(min(max(p.fraction, 0), 1))))
                    }
                    .frame(width: w - 16, height: 4)
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
                }
            }
            .overlay { if selected { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white, lineWidth: 2).padding(-3) } }
            .frame(width: w, height: h, alignment: .bottom)
    }
}

// MARK: Card

/// The card of the book chosen on the shelf, over the dimmed window (mockup EstanteTarjeta): centred from 600 pt of
/// width, a sheet along the bottom edge below. A tap outside, the ✕ or Escape closes it.
struct ShelfCardOverlay: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// On the Mac the card ignores clicks for the length of a double click after it opens: the second click of a
    /// double click lands on the dimmed background and resumes reading instead (the card may cover the book).
    @State private var armed = true
    @State private var armGeneration = 0

    private var reduceMotion: Bool { systemReduceMotion || AppEnvironment.forcedReduceMotion }
    private var book: Book? {
        guard model.viewMode == .shelf, model.trimmedQuery.isEmpty, let id = model.shelfCard else { return nil }
        return model.book(id)
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 600
            ZStack(alignment: compact ? .bottom : .center) {
                if let book {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                        .onTapGesture { armed ? close() : read(book) }
                        .accessibilityLabel(armed ? "Cerrar la tarjeta" : "Leer")
                        .accessibilityAddTraits(.isButton)
                        .transition(.opacity)
                    ShelfCard(book: book, location: model.library.location, compact: compact,
                              read: { read(book) }, ficha: { ficha(book) }, delete: { model.delete([book.id]) }, close: close)
                        .frame(maxWidth: compact ? .infinity : 620)
                        .padding(compact ? 0 : 24)
                        .allowsHitTesting(armed)
                        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.scale(scale: 0.96).combined(with: .opacity))
                        .id(book.id)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: compact ? .bottom : .center)
        }
        .animation(.easeOut(duration: 0.18), value: model.shelfCard)
        // Only a card that opens is disarmed; moving it with the arrows keeps it armed.
        .onChange(of: model.shelfCard) { old, new in
            if old == nil, new != nil { arm() }
        }
    }

    private func arm() {
        #if os(macOS)
        armed = false
        armGeneration += 1
        let generation = armGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) {
            if generation == armGeneration { armed = true }
        }
        #endif
    }

    private func close() { model.shelfCard = nil }

    private func read(_ b: Book) {
        PerfMarks.readTapped = Date()
        app.openReader(b.id)
    }

    private func ficha(_ b: Book) {
        model.shelfCard = nil
        model.ficha = LibraryModel.FichaRequest(bookIds: [b.id], index: 0, afterImport: false)
    }
}

struct ShelfCard: View {
    let book: Book
    let location: LecturasLocation
    var compact: Bool
    var read: () -> Void
    var ficha: () -> Void
    var delete: () -> Void
    var close: () -> Void

    /// «p. 132 de 412 · hace 2 h», or the length of a book never opened.
    static func progressLine(_ b: Book) -> String {
        let line = ProgressText.line(b)
        if !line.isEmpty { return line }
        return (b.format == .epub ? "≈ " : "") + Format.number(b.pageCount) + (b.pageCount == 1 ? " página" : " páginas")
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 18) {
                    Capsule().fill(Theme.chipBorder).frame(width: 40, height: 4).accessibilityHidden(true)
                    HStack(alignment: .top, spacing: 18) {
                        CoverView(book: book, location: location, width: 104)
                        VStack(alignment: .leading, spacing: 0) {
                            heading
                            Spacer(minLength: 12)
                            progress
                        }
                        .frame(minHeight: 156)
                    }
                    buttons
                }
                .padding(EdgeInsets(top: 10, leading: 20, bottom: 24, trailing: 20))
                .background(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous)
                    .fill(Theme.bar).ignoresSafeArea(edges: .bottom))
            } else {
                HStack(alignment: .top, spacing: 28) {
                    CoverView(book: book, location: location, width: 184)
                    VStack(alignment: .leading, spacing: 0) {
                        heading
                        Spacer(minLength: 16)
                        progress
                        buttons.padding(.top, 16)
                    }
                    .frame(minHeight: 276)
                }
                .padding(28)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.bar))
            }
        }
        .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier(AXID.shelfCard)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(book.title)
                    .font(AppFont.serif(compact ? 21 : 27, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(AXID.shelfCardTitle)
                IconButton(systemName: "xmark", label: "Cerrar", size: Adaptive.minHit, action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AXID.shelfCardClose)
            }
            if !book.author.isEmpty {
                Text(book.author).font(AppFont.ui(15)).foregroundStyle(Theme.text).lineLimit(2).padding(.top, 8)
            }
            Text("\(book.category.typeLabel) · \(ProgressText.state(book))")
                .font(AppFont.ui(13)).foregroundStyle(Theme.text2).lineLimit(1).padding(.top, 4)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.border)
                    Capsule().fill(Theme.accent)
                        .frame(width: g.size.width * CGFloat(min(max(book.progress?.fraction ?? 0, 0), 1)))
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
            Text(Self.progressLine(book))
                .font(AppFont.ui(13)).foregroundStyle(Theme.text2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(action: read) {
                Text(ProgressText.readButton(book))
                    .font(AppFont.ui(14, .semibold)).foregroundStyle(Theme.bar).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 44)
                    .background(Capsule().fill(Theme.text))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier(AXID.shelfCardRead)
            Button(action: ficha) {
                Text("Ficha")
                    .font(AppFont.ui(14, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .overlay(Capsule().strokeBorder(Theme.chipBorder, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Abre la ficha")
            .accessibilityIdentifier(AXID.shelfCardFicha)
            Menu {
                Button("Eliminar…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .overlay(Circle().strokeBorder(Theme.chipBorder, lineWidth: 1))
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Más acciones")
            .accessibilityIdentifier(AXID.shelfCardMore)
        }
    }
}
