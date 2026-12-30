import LienzoCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Name of the canvas coordinate space (screen points of the canvas view). Gestures of cards,
/// handles and the background report locations in it.
enum CanvasSpace {
    static let name = "lienzo.canvas"
}

/// Maps a location reported in the `CanvasSpace` coordinate space of a card to canvas points. Identity where
/// cards live in the canvas's SwiftUI hierarchy (iPad, snapshots); on the Mac the cards are hosted in world
/// coordinates (`WorldHostView`) and the converter applies the viewport.
struct CanvasPointConverter {
    let convert: (CGPoint) -> CGPoint

    static let identity = CanvasPointConverter { $0 }

    func callAsFunction(_ point: CGPoint) -> CGPoint { convert(point) }

    /// Location and translation of a drag in canvas points.
    func drag(_ value: DragGesture.Value) -> (location: CGPoint, translation: CGSize) {
        let location = convert(value.location), start = convert(value.startLocation)
        return (location, CGSize(width: location.x - start.x, height: location.y - start.y))
    }
}

extension EnvironmentValues {
    @Entry var canvasPoint = CanvasPointConverter.identity
}

/// When the right-edge connect dot is shown.
enum ConnectHandleVisibility: Equatable {
    case hidden
    /// On hover or selection.
    case onHover
    /// Always (the card is the source of the connection being dragged).
    case forced
}

/// Kind-specific data a card needs besides its `Item`.
enum CardDetail: Equatable {
    case none
    case board(BoardCardInfo?)
    case ref(RefCardInfo?)
    case image(ImageCardInfo?)
    /// Link and video cards: their stored preview image / site icon.
    case link(LinkPreviewInfo?)
    case column(childCount: Int, dropLineY: CGFloat?)
}

/// One card on the canvas, laid out at its world size (the canvas applies `scaleEffect` and the
/// screen offset). Handles selection/hover chrome, drag-to-move, the connect dot, the resize
/// handle, the context menu and accessibility.
///
/// The view is `Equatable` (the app model reference is ignored) and does not take the zoom: neither
/// panning nor zooming re-evaluates card bodies (CA6). What must keep a constant on-screen size (selection
/// outline, handles, agent badge) reads the zoom itself through `ZoomReader`, so only
/// the chrome on screen follows each zoom step. Media cards get `mediaScale`, the zoom rounded up to a power
/// of two, for the pixel size of their images.
struct CanvasCardView: View, Equatable {
    let item: Item
    /// World size (height is ignored for auto-height cards).
    let size: CGSize
    let autoHeight: Bool
    let detail: CardDetail
    let isSelected: Bool
    let showsResizeHandle: Bool
    let connectHandle: ConnectHandleVisibility
    let isConnectTarget: Bool
    let isDropTarget: Bool
    let isLifted: Bool
    /// The zoom rounded up to a power of two (`CardScale.media`): resolution of preview images.
    let mediaScale: CGFloat
    let agentEdit: AgentEdit?
    let flash: FlashState?
    /// Video cards: the inline player overlay is open over the thumbnail.
    var isPlayingVideo: Bool = false
    /// Link / video cards: the preview is being fetched.
    var isLoadingPreview: Bool = false
    /// Drawn invisible (the inline note editor covers it).
    var isHidden: Bool = false
    let app: AppModel

    @Environment(\.canvasPoint) private var canvasPoint
    @State private var handleHovering = false
    /// Links of a rendered note, for clicks on them (see `NoteCardView`).
    @State private var linkHits = NoteLinkHits()

    /// Compares plain values only (the app model is ignored), so it needs no actor isolation.
    nonisolated static func == (a: CanvasCardView, b: CanvasCardView) -> Bool {
        a.item == b.item && a.size == b.size && a.autoHeight == b.autoHeight && a.detail == b.detail
            && a.isSelected == b.isSelected && a.showsResizeHandle == b.showsResizeHandle
            && a.connectHandle == b.connectHandle && a.isConnectTarget == b.isConnectTarget
            && a.isDropTarget == b.isDropTarget && a.isLifted == b.isLifted
            && a.mediaScale == b.mediaScale && a.agentEdit == b.agentEdit && a.flash == b.flash
            && a.isPlayingVideo == b.isPlayingVideo && a.isLoadingPreview == b.isLoadingPreview && a.isHidden == b.isHidden
    }

    private var syncContext: SyncCardContext? {
        app.sync.map { host in SyncCardContext(host: host) { [app] in app.extendSelection(boardId: $0) } }
    }

    var body: some View {
        if let look = item.look {
            card(ElementShape(look: look))
        } else {
            card(RoundedRectangle(cornerRadius: item.kind == .column ? 12 : Theme.cardRadius, style: .continuous))
        }
    }

    private func card<S: InsettableShape>(_ shape: S) -> some View {
        ZStack(alignment: .topLeading) { content }
        .frame(width: size.width, height: autoHeight ? nil : size.height, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: autoHeight)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height in
            if autoHeight { app.document.reportMeasuredHeight(height, for: item.id) }
        })
        .background(background(shape))
        .clipShape(shape)
        .overlay(border(shape))
        .overlay(highlight(shape))
        .contentShape(shape)
        // Handles come after `contentShape` so the parts sticking out of the card stay clickable.
        .overlay(alignment: .topLeading) { agentBadge }
        .overlay(alignment: .bottomLeading) { agentShownAtProbe }
        .overlay(alignment: .trailing) { connectDot }
        .overlay(alignment: .bottomTrailing) { resizeHandle }
        .overlay(alignment: .leading) { wrapHandle }
        .overlay(alignment: .bottom) { addStickyButton }
        .gesture(moveGesture)
        .simultaneousGesture(TapGesture(count: 2).onEnded { app.cardDoubleTapped(item.id) })
        .simultaneousGesture(SpatialTapGesture().onEnded { value in
            // A click on a link of the note opens it (the location is in the card's coordinates, which
            // are the note's: the content sits at the card's origin).
            let link = item.kind == .note ? linkHits.url(at: value.location) : nil
            app.cardTapped(item.id, link: link)
        })
        .contextMenu { CardContextMenu(app: app, item: item) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(item.kind.rawValue)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(AccessibilityID.card(item.id))
        .opacity(isHidden ? 0 : 1)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .note:
            if let look = item.look {
                ElementTextLayout(look: look, minHeight: CGFloat(item.h ?? look.minHeight(width: Double(size.width), fontScale: item.fontScale))) {
                    VStack(spacing: -6) {
                        if look.isShape, let icon = item.content.icon {
                            ElementIconView(name: icon, size: ElementLook.iconSize).padding(.top, 10)
                        }
                        note(look)
                    }
                }
            } else {
                note(nil)
            }
        case .board:
            BoardCardView(info: detail.boardInfo, sync: syncContext)
        case .ref:
            RefCardView(info: detail.refInfo, sync: syncContext)
        case .column:
            ColumnCardView(title: item.content.title ?? "", childCount: detail.columnChildCount, dropLineY: detail.columnDropLineY)
        case .link:
            LinkCardView(itemId: item.id, content: item.content, preview: detail.linkPreview, width: size.width, scale: mediaScale,
                         isLoading: isLoadingPreview)
        case .video:
            VideoCardView(itemId: item.id, content: item.content, preview: detail.linkPreview, width: size.width, scale: mediaScale,
                          isPlaying: isPlayingVideo, isLoading: isLoadingPreview,
                          onPlay: { app.playVideo(item.id) },
                          onOpenExternal: { app.openItemExternally(item.id) })
        case .image:
            ImageCardView(itemId: item.id, info: detail.imageInfo, width: size.width, scale: mediaScale)
        }
    }

    private func note(_ look: ElementLook?) -> some View {
        NoteCardView(itemId: item.id, text: item.content.text ?? "", linkHits: linkHits, look: look, fontScale: CGFloat(item.fontScale)) { line in
            app.toggleChecklist(itemId: item.id, line: line)
        }
    }

    private var accessibilityTitle: String {
        switch detail {
        case .board(let info): return info?.title ?? "Tablero"
        case .ref(let info): return info.map { $0.cardTitle ?? $0.boardTitle } ?? "Referencia"
        case .image(let info): return info?.title ?? "Imagen"
        default: return item.intrinsicTitle ?? ""
        }
    }

    // MARK: Chrome

    @ViewBuilder private func background(_ shape: some InsettableShape) -> some View {
        if let look = item.look {
            ElementBackground(look: look, color: item.color)
        } else if item.kind == .column {
            shape.fill(item.color == nil ? Theme.columnBackground : Theme.cardFill(item.color))
        } else {
            shape.fill(Theme.cardFill(item.color))
                .shadow(color: Theme.cardShadow.opacity(isLifted ? 2.2 : 1), radius: isLifted ? 10 : 3, y: isLifted ? 6 : 1)
        }
    }

    @ViewBuilder private func border(_ shape: some InsettableShape) -> some View {
        switch item.kind {
        case .note where item.look != nil: EmptyView()
        case .ref:
            shape.strokeBorder(Theme.reference, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        case .column:
            if isDropTarget {
                ZoomReader(canvas: app.canvas) { scale in
                    let px = 1 / scale
                    shape.strokeBorder(Theme.selection, style: StrokeStyle(lineWidth: 2 * px, dash: [6 * px, 4 * px]))
                }
            }
        default:
            shape.strokeBorder(Theme.cardBorder, lineWidth: 0.5)
        }
    }

    @ViewBuilder private func highlight(_ shape: some InsettableShape) -> some View {
        if agentEdit != nil || isSelected || isConnectTarget || flash != nil {
            ZoomReader(canvas: app.canvas) { scale in
                let px = 1 / scale
                ZStack {
                    if let agentEdit, !isSelected {
                        AgentOutline(edit: agentEdit, shape: shape, lineWidth: 2 * px)
                    }
                    if isSelected {
                        shape.inset(by: -2.5 * px).stroke(Theme.selection, lineWidth: 2 * px)
                    }
                    if isConnectTarget {
                        shape.inset(by: -4 * px).stroke(Theme.selection, style: StrokeStyle(lineWidth: 2 * px, dash: [6 * px, 4 * px]))
                    }
                    if let flash {
                        FlashOutline(flash: flash, shape: shape, lineWidth: 4 * px)
                            .accessibilityElement()
                            .accessibilityLabel("Tarjeta resaltada")
                            .accessibilityIdentifier(AccessibilityID.cardFlash(item.id))
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var agentBadge: some View {
        if let agentEdit {
            ZoomReader(canvas: app.canvas) { scale in
                // Computed outside the (nonisolated) alignment-guide closure.
                let lift = 4 / scale
                AgentBadge(edit: agentEdit)
                    .accessibilityIdentifier(AccessibilityID.cardAgentBadge(item.id))
                    .scaleEffect(1 / scale, anchor: .bottomLeading)
                    .alignmentGuide(.top) { d in d[.bottom] + lift }
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var agentShownAtProbe: some View {
        if AgentShownAtProbe.isEnabled, let agentEdit {
            AgentShownAtProbe(itemId: item.id, edit: agentEdit)
        }
    }

    /// The pointer position is tracked once for the whole canvas (`CanvasModel.hoveredCardId`, see
    /// `CanvasHoverTracking`): a hover region per card made every pan / zoom step hit-test all of them (CA6).
    @ViewBuilder private var connectDot: some View {
        if connectHandle == .forced || (connectHandle == .onHover && (handleHovering || isSelected)) {
            ZoomReader(canvas: app.canvas) { scale in connectDot(px: 1 / scale) }
        } else if connectHandle == .onHover {
            HoverReader(canvas: app.canvas, id: item.id) { hovered in
                if hovered { ZoomReader(canvas: app.canvas) { scale in connectDot(px: 1 / scale) } }
            }
        }
    }

    private func connectDot(px: CGFloat) -> some View {
        let diameter = 12 * px
        return Circle()
            .fill(Theme.cardBackground)
            .overlay(Circle().strokeBorder(Theme.selection, lineWidth: 2 * px))
            .frame(width: diameter, height: diameter)
            .padding(5 * px)
            .contentShape(Circle())
            .offset(x: diameter / 2 + 5 * px)
            .onHover { handleHovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(CanvasSpace.name))
                    .onChanged { app.connectDragChanged(from: item.id, location: canvasPoint($0.location)) }
                    .onEnded { app.connectDragEnded(from: item.id, location: canvasPoint($0.location)) }
            )
            .help("Arrastra hasta otra tarjeta para conectarlas")
            .accessibilityLabel("Conectar")
            .accessibilityIdentifier(AccessibilityID.cardConnectHandle(item.id))
    }

    /// «+» under a selected sticky note: another one below, in the same color and size.
    @ViewBuilder private var addStickyButton: some View {
        if showsResizeHandle, item.look == .sticky, let preset = item.element {
            ZoomReader(canvas: app.canvas) { scale in
                Button { app.createElement(preset, below: item) } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.selection)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Añadir otra nota adhesiva debajo")
                .accessibilityLabel("Añadir otra nota adhesiva")
                .accessibilityIdentifier(AccessibilityID.cardAddSticky(item.id))
                .scaleEffect(1 / scale, anchor: .bottom)
                .offset(y: 30 / scale)
            }
        }
    }

    @ViewBuilder private var resizeHandle: some View {
        if showsResizeHandle {
            ZoomReader(canvas: app.canvas) { scale in resizeHandle(px: 1 / scale) }
        }
    }

    private func resizeHandle(px: CGFloat) -> some View {
        let side = 14 * px
        return ResizeGrip()
            .stroke(Theme.selection, style: StrokeStyle(lineWidth: 1.6 * px, lineCap: .round))
            .frame(width: side, height: side)
            .padding(3 * px)
            .contentShape(Rectangle())
            #if os(macOS)
            .onHover { inside in
                (inside ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            }
            #endif
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(CanvasSpace.name))
                    .onChanged { let d = canvasPoint.drag($0); app.resizeChanged(item.id, translation: d.translation, location: d.location) }
                    .onEnded { let d = canvasPoint.drag($0); app.resizeEnded(item.id, translation: d.translation, location: d.location) }
            )
            .accessibilityLabel("Cambiar tamaño")
            .accessibilityIdentifier(AccessibilityID.cardResizeHandle(item.id))
    }

    /// Free text: a bar on the left edge that changes only the width its text wraps at (the corner scales it).
    /// On the left because the right edge holds the connect dot.
    @ViewBuilder private var wrapHandle: some View {
        if showsResizeHandle && item.look == .text {
            ZoomReader(canvas: app.canvas) { scale in wrapHandle(px: 1 / scale) }
        }
    }

    private func wrapHandle(px: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2 * px)
            .fill(Theme.selection)
            .frame(width: 4 * px, height: 18 * px)
            .padding(.horizontal, 5 * px)
            .padding(.vertical, 4 * px)
            .contentShape(Rectangle())
            .offset(x: -7 * px)
            #if os(macOS)
            .onHover { inside in
                (inside ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            }
            #endif
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(CanvasSpace.name))
                    .onChanged { let d = canvasPoint.drag($0); app.resizeChanged(item.id, translation: d.translation, location: d.location, wrap: true) }
                    .onEnded { let d = canvasPoint.drag($0); app.resizeEnded(item.id, translation: d.translation, location: d.location, wrap: true) }
            )
            .accessibilityLabel("Cambiar ancho del texto")
            .accessibilityIdentifier(AccessibilityID.cardWrapHandle(item.id))
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(CanvasSpace.name))
            .onChanged { let d = canvasPoint.drag($0); app.cardDragChanged(item.id, translation: d.translation, location: d.location) }
            .onEnded { let d = canvasPoint.drag($0); app.cardDragEnded(item.id, translation: d.translation, location: d.location) }
    }
}

/// The current zoom, read through observation by the view it wraps: only that view is re-evaluated when the
/// zoom changes (card bodies are not). The value is never below 0.01.
struct ZoomReader<Content: View>: View {
    let canvas: CanvasModel
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(max(canvas.zoomScale, 0.01)) }
}

/// Whether the pointer is over card `id` (`CanvasModel.hoveredCardId`), read through observation by the
/// view it wraps only.
struct HoverReader<Content: View>: View {
    let canvas: CanvasModel
    let id: String
    @ViewBuilder let content: (Bool) -> Content

    var body: some View { content(canvas.hoveredCardId == id) }
}

/// Tracks the pointer over the canvas content for `CanvasModel.hoveredCardId`. `canvasPoint` maps the
/// reported locations (in `CanvasSpace`) to canvas points.
struct CanvasHoverTracking: ViewModifier {
    let app: AppModel
    var canvasPoint = CanvasPointConverter.identity

    func body(content: Content) -> some View {
        content.onContinuousHover(coordinateSpace: .named(CanvasSpace.name)) { phase in
            switch phase {
            case .active(let location): app.canvasHovered(at: canvasPoint(location))
            case .ended: app.canvasHovered(at: nil)
            }
        }
    }
}

/// Zoom levels the card bodies depend on.
enum CardScale {
    /// The zoom rounded up to a power of two between 1/4 and 2: the resolution media cards decode their
    /// images at. Zooming re-evaluates them only when it crosses a power of two.
    static func media(_ scale: CGFloat) -> CGFloat {
        let clamped = min(2, max(0.25, scale))
        return pow(2, log2(clamped).rounded(.up))
    }
}

extension CardDetail {
    var boardInfo: BoardCardInfo? { if case .board(let i) = self { return i } else { return nil } }
    var refInfo: RefCardInfo? { if case .ref(let i) = self { return i } else { return nil } }
    var imageInfo: ImageCardInfo? { if case .image(let i) = self { return i } else { return nil } }
    var linkPreview: LinkPreviewInfo? { if case .link(let i) = self { return i } else { return nil } }
    var columnChildCount: Int { if case .column(let n, _) = self { return n } else { return 0 } }
    var columnDropLineY: CGFloat? { if case .column(_, let y) = self { return y } else { return nil } }
}

/// Bottom-right resize grip (two diagonal strokes).
private struct ResizeGrip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.35))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.maxY))
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.7))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.7, y: rect.maxY))
        return path
    }
}

/// Purple outline of a card recently changed by an agent (fades out over 10 s).
private struct AgentOutline<S: InsettableShape>: View {
    let edit: AgentEdit
    let shape: S
    let lineWidth: CGFloat

    var body: some View {
        TimelineView(.periodic(from: edit.at, by: 1)) { context in
            let age = context.date.timeIntervalSince(edit.at)
            let opacity = max(0, min(1, 1 - (age - AgentEdit.highlightDuration * 0.6) / (AgentEdit.highlightDuration * 0.4)))
            shape.inset(by: -lineWidth).stroke(Theme.agent.opacity(opacity), lineWidth: lineWidth)
        }
    }
}

/// "Claude · hace N s" label above a card changed by an agent ("Claude · importado (.lienzo)" for
/// agent cards that arrived in an imported archive).
private struct AgentBadge: View {
    let edit: AgentEdit

    var body: some View {
        TimelineView(.periodic(from: edit.at, by: 1)) { context in
            Text(AgentEdit.badgeText(for: edit, now: context.date))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.agent))
                .fixedSize()
        }
        .accessibilityLabel(edit.imported ? "Importada de \(edit.displayName)" : "Modificada por \(edit.displayName)")
    }
}

/// UI-test probe drawn with the agent highlight when the app runs with `LIENZO_EXPOSE_TIMINGS=1` (the
/// XCUITest suite sets it): an invisible text whose accessibility text is the moment the agent's change
/// appeared on the canvas (unix seconds, ms precision). The CA1 test compares it with the agent batch's
/// `createdAt`, so the live-reload latency is measured without XCUITest's own polling delay. Users never
/// get it (VoiceOver would read the number).
struct AgentShownAtProbe: View {
    let itemId: String
    let edit: AgentEdit
    @State private var shownAt: Date?

    static let isEnabled = ProcessInfo.processInfo.environment["LIENZO_EXPOSE_TIMINGS"] == "1"

    var body: some View {
        Text(shownAt.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "")
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityIdentifier(AccessibilityID.cardAgentShownAt(itemId))
            .onAppear { shownAt = Date() }
            .onChange(of: edit) { shownAt = Date() }
    }
}

/// Pulsing outline used to point at a card after navigating to it.
private struct FlashOutline<S: InsettableShape>: View {
    let flash: FlashState
    let shape: S
    let lineWidth: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSince(flash.startedAt)
            let progress = max(0, min(1, t / FlashState.duration))
            let pulse = 0.5 + 0.5 * cos(t * 2 * .pi * 1.5)
            shape.inset(by: -lineWidth)
                .stroke(Theme.selection.opacity((1 - progress) * (0.35 + 0.65 * pulse)), lineWidth: lineWidth)
        }
    }
}

/// Context menu of a card. Commands apply to the whole selection when the card is selected
/// (resolved when the command runs).
struct CardContextMenu: View {
    let app: AppModel
    let item: Item

    var body: some View {
        switch item.kind {
        case .link:
            Button("Abrir enlace") { app.openItem(item.id) }
            Button("Actualizar vista previa") { app.refreshLinkPreview(item.id) }
            Button("Editar título") { app.startEditing(item.id) }
        case .video:
            Button("Reproducir aquí") { app.playVideo(item.id) }
            Button("Abrir en YouTube") { app.openItemExternally(item.id) }
            Button("Actualizar vista previa") { app.refreshLinkPreview(item.id) }
        case .board, .ref:
            Button("Abrir") { app.openItem(item.id) }
        case .note, .column:
            Button("Editar") { app.startEditing(item.id) }
        case .image:
            Button("Abrir imagen") { app.openItem(item.id) }
            #if os(macOS)
            Button("Mostrar en Finder") { app.revealImageInFinder(item.id) }
            #endif
        }
        if item.kind == .note { ElementConvertMenu(app: app, item: item) }
        Menu("Color") {
            ForEach([ItemColor?.none] + ItemColor.allCases.map { Optional($0) }, id: \.self) { color in
                Button {
                    app.setColor(color, for: app.targetIds(for: item.id))
                } label: {
                    if item.color == color {
                        Label(Theme.colorName(color), systemImage: "checkmark")
                    } else {
                        Text(Theme.colorName(color))
                    }
                }
            }
        }
        Divider()
        Button("Copiar enlace a tarjeta") { app.copyDeepLink(item.id) }
        Button("Copiar ID para agente") { app.copyID(item.id) }
        Divider()
        Button("Duplicar") { app.duplicate(app.targetIds(for: item.id)) }
        Button("Eliminar", role: .destructive) { app.delete(app.targetIds(for: item.id)) }
    }
}

