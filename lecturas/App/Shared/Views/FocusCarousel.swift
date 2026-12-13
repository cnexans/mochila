import LecturasCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The Focus carousel (docs/SPEC.md «Library UI» Focus carousel, mockup Main): the focused cover large in the center
/// with a white outline, neighbours rotated in 3D (±44° at 71 %, ±52° at 59 % and 70 % opacity), the area tinted from
/// the focused cover (`FocusTint`), title, «Autor · Año», chips and «Seguir en p. 132» / «Ficha».
///
/// Only the visible ±4 items are live views; covers come pre-decoded from `CoverCache`. Navigation: ←/→ (the app's key
/// handling), drag (finger, pencil, mouse), two-finger horizontal trackpad scroll, the ‹ › buttons, a tap on a side
/// cover. Activate the focused cover to resume reading.
struct FocusCarousel: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.displayScale) private var displayScale
    private var reduceMotion: Bool { systemReduceMotion || AppEnvironment.forcedReduceMotion }

    /// The measured height of the title / author / chips / buttons block (it grows with Dynamic Type; review round 3:
    /// at the largest sizes «Leer» and «Ficha» were cut off below the carousel).
    @State private var infoHeight: CGFloat = 170
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // Narrow windows and accessibility text sizes: the counter goes under the buttons (review round 3: at 400 pt
            // it was drawn over «Ficha»; at the largest size it ran off the right edge).
            let counterInline = size.width < 600 || typeSize.isAccessibilitySize
            let infoH = max(infoHeight + 14, 150)
            // By height, and narrow enough that the first side cover stays whole on screen (iPad portrait, Split View:
            // review round 2); its outer edge is ~1.3 cover widths from the centre.
            let byHeight = min(max((size.height - infoH) * 0.86, 90), 560) / CoverRenderer.aspect
            let coverW = max(min(byHeight, (size.width / 2 - 14) / 1.3), 64).rounded()
            let coverH = (coverW * CoverRenderer.aspect).rounded()
            let perSide = size.width > 1500 ? 3 : 2
            let focus = model.focusIndex
            ZStack {
                tint.ignoresSafeArea()
                // Covers.
                Strip(model: model, focus: focus, coverW: coverW, perSide: perSide,
                      reduceMotion: reduceMotion, openReader: openReader, openFicha: openFicha)
                .frame(width: size.width, height: coverH + 40)
                .position(x: size.width / 2, y: (size.height - infoH) / 2 + 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.focusedBook.map(Self.accessibilityLabel) ?? "")
                .accessibilityHint("Desliza hacia arriba o abajo para cambiar de libro. Doble toque para seguir leyendo.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAdjustableAction { dir in
                    switch dir {
                    case .increment: move(1)
                    case .decrement: move(-1)
                    @unknown default: break
                    }
                }
                .accessibilityAction { if let book = model.focusedBook { openReader(book) } }
                .accessibilityAction(named: Text("Ficha")) { openFicha() }
                .accessibilityIdentifier(AXID.carousel)

                // ‹ ›: beside the focused cover when there is room, else over the side covers' edge.
                HStack {
                    arrowButton("chevron.left", "Libro anterior", AXID.focusPrev) { move(-1) }.disabled(focus == 0).opacity(focus == 0 ? 0.35 : 1)
                    Spacer()
                    arrowButton("chevron.right", "Libro siguiente", AXID.focusNext) { move(1) }.disabled(focus >= model.books.count - 1).opacity(focus >= model.books.count - 1 ? 0.35 : 1)
                }
                .padding(.horizontal, max(12, min(20, (size.width - coverW) / 2 - 56)))
                .position(x: size.width / 2, y: (size.height - infoH) / 2 + 8)

                // Title, author, chips, buttons.
                if let book = model.focusedBook {
                    info(book, counter: counterInline ? counterText : nil)
                        .frame(width: min(size.width - 32, 760))
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                            if abs(h - infoHeight) > 0.5 { infoHeight = h }
                        }
                        .position(x: size.width / 2, y: size.height - infoH / 2 - 6)
                }
                if !counterInline {
                    counterLabel
                        .position(x: size.width - 100, y: size.height - 16)
                }
            }
            .onAppear { prefetch(coverW: coverW); PerfLog.focusFirstFrame() }
            .onChange(of: model.focusedId) { _, _ in prefetch(coverW: coverW) }
        }
        .clipped()
    }

    private var counterText: String { "\(model.focusIndex + 1) de \(Format.number(model.books.count)) · ←/→ o deslizá" }

    private var counterLabel: some View {
        Text(counterText)
            .font(AppFont.ui(12))
            .foregroundStyle(Color.white.opacity(0.7))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityIdentifier(AXID.focusCounter)
    }

    // MARK: Pieces

    private var tint: some View {
        let hex = model.focusedBook.map { FocusTint.background($0.coverColor) } ?? "#2E4A41"
        return Rectangle()
            .fill(Color(hexString: hex) ?? Color(hex: 0x2E4A41))
            .animation(.easeInOut(duration: 0.25), value: hex)
    }

    static func accessibilityLabel(_ b: Book) -> String {
        var parts = [b.title]
        if !b.author.isEmpty { parts.append("de \(b.author)") }
        parts.append(b.category.singularName)
        parts.append(b.format == .pdf ? "\(Format.number(b.pageCount)) páginas" : "unas \(Format.number(b.pageCount)) páginas")
        parts.append(ProgressText.state(b).lowercased())
        return parts.joined(separator: ", ")
    }

    private func info(_ book: Book, counter: String?) -> some View {
        VStack(spacing: 8) {
            Text(book.title)
                .font(AppFont.serif(22, .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier(AXID.focusTitle)
            Text([book.author, book.year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(AppFont.ui(14))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
            // One row when it fits, else wrapped (large text sizes: «Largo» was cut to «L»).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { pills(book) }.fixedSize()
                FlowLayout(spacing: 6) { pills(book) }
            }
            .padding(.top, 2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actionButtons(book) }.fixedSize()
                VStack(spacing: 8) { actionButtons(book) }.fixedSize()
            }
            .padding(.top, 8)
            if counter != nil { counterLabel.padding(.top, 2) }
        }
        // Past accessibility-2 the block would push the covers off the screen; VoiceOver and Large Content still read it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private func pills(_ book: Book) -> some View {
        DarkPill(text: book.category.singularName)
        DarkPill(text: Format.lengthChip(pages: book.pageCount, estimated: book.format == .epub))
        if let t = book.tags.first { DarkPill(text: t) }
        DarkPill(text: ProgressText.state(book))
    }

    @ViewBuilder private func actionButtons(_ book: Book) -> some View {
        Button { openReader(book) } label: {
            Text(ProgressText.readButton(book)).font(AppFont.ui(14, .semibold)).foregroundStyle(Color(hex: 0x1D1D1F))
                .lineLimit(1)
                .padding(.horizontal, 22).padding(.vertical, 6).frame(minHeight: 40)
                .background(Capsule().fill(Color.white))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AXID.focusRead)
        Button { openFicha() } label: {
            Text("Ficha").font(AppFont.ui(14, .semibold)).foregroundStyle(Color.white)
                .lineLimit(1)
                .padding(.horizontal, 18).padding(.vertical, 6).frame(minHeight: 40)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.75), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre la ficha")
        .accessibilityIdentifier(AXID.focusFicha)
    }

    /// ‹ ›: a dark translucent disc with a shadow, legible over the white first pages most PDF covers are (review
    /// round 3: the white chevron on a white 16 % disc vanished over them).
    private func arrowButton(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black.opacity(0.42)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: Motion

    private var animation: Animation { Self.motion(reduced: reduceMotion) }

    /// The carousel's step animation (also used by the keyboard and the perf sweep).
    static func motion(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.86)
    }

    /// One animated step of the Focus carousel from outside the view (arrow keys, perf sweep).
    @MainActor static func step(_ model: LibraryModel, by delta: Int) {
        model.noteFocusMotion()
        FrameMeter.shared.motion()
        #if os(macOS)
        let reduced = AppEnvironment.forcedReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        let reduced = AppEnvironment.forcedReduceMotion || UIAccessibility.isReduceMotionEnabled
        #endif
        withAnimation(motion(reduced: reduced)) { model.focus(index: model.focusIndex + delta) }
    }

    private func move(_ delta: Int) {
        model.noteFocusMotion()
        FrameMeter.shared.motion()
        withAnimation(animation) { model.focus(index: model.focusIndex + delta) }
    }

    // Only the strip observes per-frame gesture state. Keep metadata layout and focus
    // persistence out of the drag loop, even for large libraries.
    private struct Strip: View {
        let model: LibraryModel
        let focus: Int
        let coverW: CGFloat
        let perSide: Int
        let reduceMotion: Bool
        let openReader: (Book) -> Void
        let openFicha: () -> Void
        private var animation: Animation { FocusCarousel.motion(reduced: reduceMotion) }
        /// Current drag, in items (positive = dragged to the right, towards earlier books).
        @State private var shift: CGFloat = 0
        @State private var scrollAccum: CGFloat = 0


        var body: some View {
            let center = focus - Int(shift.rounded())
            ZStack {
                ForEach(visibleRange(focus: center, perSide: perSide), id: \.self) { i in
                    coverItem(model.books[i], index: i, rel: CGFloat(i - focus) + shift, coverW: coverW, perSide: perSide)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(dragGesture(itemWidth: coverW * 0.9))
            .horizontalScroll { dx, ended in handleScroll(dx, ended: ended, itemWidth: coverW * 0.9) }
        }

        private func visibleRange(focus: Int, perSide: Int) -> [Int] {
            guard !model.books.isEmpty else { return [] }
            let reach = perSide + 2
            let lo = max(0, focus - reach), hi = min(model.books.count - 1, focus + reach)
            return lo <= hi ? Array(lo...hi) : []
        }

        /// Piecewise placement of an item at relative position `rel` (0 = focused).
        private func placement(_ rel: CGFloat, coverW: CGFloat, perSide: Int) -> (x: CGFloat, scale: CGFloat, angle: Double, opacity: Double) {
            let a = abs(rel), s: CGFloat = rel < 0 ? -1 : 1
            // Anchors at |rel| = 0, 1, 2, 3, 4.
            let xs: [CGFloat] = [0, coverW * 1.02, coverW * 1.78, coverW * 2.42, coverW * 2.95]
            let scales: [CGFloat] = [1, 0.71, 0.59, 0.52, 0.46]
            let angles: [Double] = [0, 44, 52, 56, 58]
            var opac: [Double] = [1, 1, 0.7, 0.45, 0]
            if perSide >= 3 { opac = [1, 1, 0.75, 0.55, 0] }
            let k = min(Int(a), 3), f = min(a - CGFloat(k), 1)
            func lerp<T: BinaryFloatingPoint>(_ v: [T]) -> T { v[k] + (v[k + 1] - v[k]) * T(f) }
            var opacity = lerp(opac)
            if a > CGFloat(perSide) + 0.5 { opacity = max(0, opacity - Double(a - CGFloat(perSide) - 0.5) * 2) }
            if reduceMotion {
                return (s * lerp(xs), lerp(scales), 0, a < 0.5 ? 1 : max(0, opacity * 0.55))
            }
            return (s * lerp(xs), lerp(scales), Double(s) * lerp(angles), opacity)
        }

        @ViewBuilder
        private func coverItem(_ book: Book, index: Int, rel: CGFloat, coverW: CGFloat, perSide: Int) -> some View {
            let p = placement(rel, coverW: coverW, perSide: perSide)
            let isFocused = abs(rel) < 0.5
            CoverView(book: book, location: model.library.location, width: coverW)
                .overlay {
                    RoundedRectangle(cornerRadius: max(6, coverW * 0.04), style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 3)
                        .padding(-9)
                        .opacity(max(0, 1 - Double(abs(rel)) * 2.5))
                }
                .onTapGesture {
                    if isFocused { openReader(book) } else { withAnimation(animation) { model.focus(index: index) } }
                }
                .overlay(alignment: .topTrailing) {
                    if isFocused {
                        Button { openFicha() } label: {
                            Image(systemName: "info.circle.fill").font(.title2).foregroundStyle(.white)
                                .frame(width: 44, height: 44).background(.black.opacity(0.65), in: Circle())
                        }.buttonStyle(.plain).accessibilityLabel("Ficha")
                    }
                }
                .contextMenu {
                    Button("Ficha") { model.ficha = .init(bookIds: [book.id], index: 0, afterImport: false) }
                }
                .scaleEffect(p.scale)
                .rotation3DEffect(.degrees(-p.angle), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.55)
                .offset(x: p.x)
                .opacity(p.opacity)
                .zIndex(Double(10 - abs(rel)))
                .allowsHitTesting(p.opacity > 0.05)
        }

        private func dragGesture(itemWidth: CGFloat) -> some Gesture {
            DragGesture(minimumDistance: 6)
                .onChanged { v in
                    model.noteFocusMotion()
                    FrameMeter.shared.motion()
                    shift = FocusCarousel.dragOffset(v.translation.width / itemWidth, focus: focus, count: model.books.count)
                }
                .onEnded { v in
                    let predicted = v.predictedEndTranslation.width / itemWidth
                    let steps = FocusCarousel.snapSteps(actual: v.translation.width / itemWidth, predicted: predicted)
                    let target = min(max(focus - steps, 0), max(model.books.count - 1, 0))
                    model.noteFocusMotion()
                    FrameMeter.shared.motion()
                    withAnimation(animation) {
                        model.focus(index: target)
                        shift = 0
                    }
                }
        }

        /// Two-finger horizontal trackpad scroll: follows the fingers, snaps to the nearest item when they lift.
        private func handleScroll(_ dx: CGFloat, ended: Bool, itemWidth: CGFloat) {
            model.noteFocusMotion()
            FrameMeter.shared.motion()
            if ended {
                let steps = Int((scrollAccum / itemWidth).rounded())
                scrollAccum = 0
                let target = min(max(focus - steps, 0), max(model.books.count - 1, 0))
                withAnimation(animation) {
                    model.focus(index: target)
                    shift = 0
                }
                return
            }
            scrollAccum += dx
            // Never more than 6 items per gesture.
            scrollAccum = min(max(scrollAccum, -itemWidth * 6), itemWidth * 6)
            shift = FocusCarousel.dragOffset(scrollAccum / itemWidth, focus: focus, count: model.books.count)
        }

    }

    static func dragOffset(_ raw: CGFloat, focus: Int, count: Int) -> CGFloat {
        let limit = min(max(raw, CGFloat(focus - max(0, count - 1))), CGFloat(focus))
        let excess = raw - limit
        return limit + 0.24 * excess / (1 + abs(excess))
    }

    static func snapSteps(actual: CGFloat, predicted: CGFloat) -> Int {
        // Project only the remaining momentum, capped so the destination is already rendered.
        Int((actual + min(1.2, max(-1.2, (predicted - actual) * 0.55))).rounded())
    }

    private func openFicha() {
        guard let b = model.focusedBook else { return }
        model.ficha = LibraryModel.FichaRequest(bookIds: [b.id], index: 0, afterImport: false)
    }

    private func openReader(_ b: Book) {
        PerfMarks.readTapped = Date()
        app.openReader(b.id)
    }

    private func prefetch(coverW: CGFloat) {
        let i = model.focusIndex
        let lo = max(0, i - 6), hi = min(model.books.count - 1, i + 6)
        guard lo <= hi else { return }
        CoverCache.shared.prefetch(Array(model.books[lo...hi]), location: model.library.location,
                                   pixelWidth: Int(coverW * max(displayScale, 1)))
    }
}

/// Timestamps for the perf log.
enum PerfMarks {
    static var readTapped: Date?

    /// A page bitmap reached the screen: closes the «Leer» → first page measurement (perf-ui, CA16).
    static func pageShown() {
        guard let t = readTapped else { return }
        readTapped = nil
        PerfLog.record(.open, Date().timeIntervalSince(t) * 1000)
        PerfLog.flush()
    }
}
