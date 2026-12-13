import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// The open sticky note (docs/SPEC.md «Tools» Nota adhesiva, D31): a 226 pt card with text above and ink below; the
/// mouse, trackpad or pen write ink; «Escribir con teclado» shows the text field.
struct StickyCard: View {
    @ObservedObject var reader: ReaderModel
    let noteId: String
    var availableWidth: CGFloat = 540
    private var width: CGFloat { min(availableWidth, reader.stickyExpanded ? 620 : 290) }
    @State private var erasing = false
    @State private var text = ""
    private var typing: Bool {
        get { reader.stickyTyping }
        nonmutating set { reader.stickyTyping = newValue }
    }
    @State private var live: [CGPoint] = []
    @FocusState private var focused: Bool

    private var note: StickyNote? { reader.stickies.first { $0.id == noteId } }

    var body: some View {
        if let note {
            let tint = Color(hexString: note.color.stickyNoteHex) ?? .yellow
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title(note)).font(AppFont.ui(12.5, .semibold)).foregroundStyle(Color.black.opacity(0.75))
                    Spacer()
                    Button { reader.stickyExpanded.toggle() } label: {
                        Image(systemName: reader.stickyExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .frame(width: 36, height: 40)
                    }
                    .accessibilityLabel(reader.stickyExpanded ? "Reducir nota" : "Ampliar nota")
                    Button { erasing.toggle(); typing = false; focused = false } label: {
                        Image(systemName: erasing ? "eraser.fill" : "eraser")
                            .frame(width: 36, height: 40)
                            .background(erasing ? Color.black.opacity(0.18) : .clear, in: Circle())
                    }
                    .accessibilityLabel(erasing ? "Volver a escribir" : "Borrar trazos")
                    Menu {
                        Button("Copiar a una hoja de página") {
                            commitText()
                            reader.notes.copyToSheet(note, text: text)
                        }
                        Divider()
                        ForEach(AnnotationColor.allCases, id: \.self) { c in
                            Button(c.displayName) { reader.updateSticky(note.id, text: nil, color: c) }
                        }
                        Divider()
                        Button("Borrar", role: .destructive) { reader.deleteSticky(note.id) }
                    } label: { Image(systemName: "ellipsis").foregroundStyle(Color.black.opacity(0.7)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Más opciones de la nota")
                }
                if typing || !note.text.isEmpty {
                    TextField("Escribí la nota", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(AppFont.hand(19))
                        .foregroundStyle(Color.black.opacity(0.85))
                        .lineLimit(1...10)
                        .focused($focused)
                        .onChange(of: focused) { _, f in if !f { commitText() } }
                        .onChange(of: text) { _, t in reader.stickyDraft = (noteId, t) }
                        .onSubmit(commitText)
                        .accessibilityIdentifier(AXID.stickyText)
                }
                // Typing a note without ink: no empty writing area under the text (review round 2).
                if !(typing && note.strokes.isEmpty) {
                    let scale = max(0.1, (width - 24) / 226)
                    inkCanvas(note)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: 226 * scale, height: CGFloat(StickyLayout.canvasHeight(note)) * scale, alignment: .topLeading)
                }
                HStack {
                    Button {
                        if typing { commitText(); typing = false } else { typing = true; focused = true }
                    } label: {
                        Text(typing ? "Listo" : "Escribir con teclado").frame(minHeight: Adaptive.minHit).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier(AXID.stickyKeyboard)
                    Spacer()
                    Button { commitText(); reader.closeSticky() } label: {
                        Text("Cerrar nota").frame(minHeight: Adaptive.minHit).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier(AXID.stickyClose)
                }
                .buttonStyle(.plain)
                .font(AppFont.ui(12.5, .medium))
                .foregroundStyle(Color.black.opacity(0.75))
            }
            .padding(12)
            .frame(width: width)
            .background(tint)
            .onAppear {
                // Rebuilt with a draft (the keyboard coming up): keep what was typed.
                if let d = reader.stickyDraft, d.id == noteId { text = d.text } else { text = note.text }
                // Rebuilt while typing (the keyboard coming up): back into the field.
                if typing { DispatchQueue.main.async { focused = true } }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AXID.stickyCard)
        }
    }

    private func title(_ n: StickyNote) -> String {
        if let p = n.anchor["page"]?.intValue { return "Nota · \(reader.pageLabel(p))" }
        return "Nota"
    }

    private func commitText() {
        if reader.stickyDraft?.id == noteId { reader.stickyDraft = nil }
        guard let note, text != note.text else { return }
        reader.updateSticky(note.id, text: text, color: nil)
    }

    private func finish(_ points: [StrokePoint]) {
        guard !points.isEmpty else { return }
        if erasing {
            reader.perform(.stickyInk) {
                try Annotations.eraseStickyInk(reader.library, id: noteId,
                                               path: points.map { Point($0.x, $0.y) }, radius: 8)
            }
        } else { reader.addStickyInk(noteId, strokes: [points]) }
    }

    private func inkCanvas(_ note: StickyNote) -> some View {
        let h = CGFloat(StickyLayout.canvasHeight(note))
        return Canvas { ctx, _ in
            ctx.withCGContext { cg in
                for s in note.strokes { InkItems.renderer.draw(InkItems.items(id: s.id, style: s.style, blob: s.stroke), in: cg) }
            }
            if live.count > 1 {
                var p = Path()
                p.addLines(live)
                ctx.stroke(p, with: .color(Color(hex: 0x1D1D1F)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: 226, height: h)
        .background(Color.white.opacity(0.25))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.black.opacity(0.08)))
        .contentShape(Rectangle())
        #if os(iOS)
        .overlay {
            // The Pencil (and, in the card, the finger) writes the note's ink (Libreta's ballpoint).
            TouchSurface(policy: SurfacePolicy(handTool: false, fingerAlwaysTool: true),
                         wet: erasing ? nil : WetInkSpec(style: Annotations.stickyInkStyle(), scale: 1),
                         hover: .dot(color: "#1C1C1E", diameter: erasing ? 16 : 3),
                         onEvent: { e in
                             if case .ended(let d) = e {
                                 let ink = TouchSurfaceView.inkPoints(d, wet: WetInkSpec(style: Annotations.stickyInkStyle(), scale: 1))
                                     .map { p -> StrokePoint in
                                         var q = p
                                         q.x = min(max(q.x, 0), 226); q.y = min(max(q.y, 0), 1010)
                                         return q
                                     }
                                 finish(ink)
                             }
                         })
                .accessibilityLabel("Escritura de la nota")
                .accessibilityIdentifier(AXID.stickyInk)
        }
        #else
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in
                let p = CGPoint(x: min(max(v.location.x, 0), 226), y: min(max(v.location.y, 0), 1010))
                live.append(p)
            }
            .onEnded { _ in
                let pts = live.map { StrokePoint(x: Double(($0.x * 100).rounded() / 100), y: Double(($0.y * 100).rounded() / 100)) }
                live = []
                finish(pts)
            })
        #endif
        .accessibilityLabel("Escritura de la nota")
    }
}

/// Where the open sticky card goes on iPad (review round 2: as a popover it opened off-screen at the left margin and
/// jumped over the bars when typing): beside its icon (right, else left), vertically centred on it, always inside the
/// page area (the bars and the scrubber are outside it; it shrinks above the software keyboard).
enum StickyCardPlacement {
    static let margin: CGFloat = 12
    static let gap: CGFloat = 10

    static func origin(icon: CGRect, card: CGSize, in bounds: CGRect) -> CGPoint {
        let m = margin
        let minX = bounds.minX + m, maxX = bounds.maxX - m - card.width
        let minY = bounds.minY + m, maxY = bounds.maxY - m - card.height
        var x = icon.maxX + gap
        if x > maxX { x = icon.minX - gap - card.width }
        if x < minX { x = icon.midX - card.width / 2 }
        x = maxX < minX ? minX : min(max(x, minX), maxX)
        var y = icon.midY - card.height / 2
        y = maxY < minY ? minY : min(max(y, minY), maxY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}

/// The open sticky icon's frame, for the page area's card overlay (iPad).
struct StickyAnchorKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The open sticky note's card over the page area (iPad): placed by `StickyCardPlacement`; a tap outside closes it.
struct StickyCardOverlay: View {
    @ObservedObject var reader: ReaderModel
    let anchors: [String: Anchor<CGRect>]
    @State private var cardSize = CGSize(width: 250, height: 250)
    /// The icon's last known frame: a relayout (the keyboard's bar appearing) can drop the anchor for a pass, and the
    /// card must not be torn down then (it would lose what is being typed).
    @State private var lastIcon: (id: String, rect: CGRect)?

    var body: some View {
        GeometryReader { g in
            let current = reader.openSticky.flatMap { id in anchors[id].map { g[$0] } }
            let icon = current ?? (lastIcon?.id == reader.openSticky ? lastIcon?.rect : nil)
            if let id = reader.openSticky, let icon {
                let bounds = CGRect(origin: .zero, size: g.size)
                let width = min(max(1, g.size.width - 24), reader.stickyExpanded ? 620 : 290)
                let shownHeight = min(cardSize.height, max(g.size.height - 2 * StickyCardPlacement.margin, 120))
                let o = StickyCardPlacement.origin(icon: icon, card: CGSize(width: width, height: shownHeight), in: bounds)
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { reader.closeSticky() }
                        .accessibilityHidden(true)
                    ScrollView(.vertical, showsIndicators: false) {
                        // Inside the scroll view the card takes its natural height, measured here.
                        StickyCard(reader: reader, noteId: id, availableWidth: width)
                            .id(id)
                            .background(GeometryReader { c in
                                Color.clear
                                    .onAppear { cardSize = c.size }
                                    .onChange(of: c.size) { _, v in cardSize = v }
                            })
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: width, height: shownHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
                    .offset(x: o.x, y: o.y)
                }
                .animation(.easeInOut(duration: 0.2), value: reader.stickyExpanded)
                .onAppear { if let current { lastIcon = (id, current) } }
                .onChange(of: current) { _, r in if let r { lastIcon = (id, r) } }
                .transition(.opacity)
            }
        }
    }
}
