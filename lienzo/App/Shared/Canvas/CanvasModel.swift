import CoreGraphics
import Foundation
import Observation

/// Card drag in progress (one or several selected cards).
struct CardDragState: Equatable {
    /// Cards moved by the drag (children of a dragged column are excluded: they follow it).
    var ids: [String]
    /// World frames at the start of the drag (local version wins over concurrent agent edits).
    var startFrames: [String: CGRect]
    /// Card under the pointer when the drag started.
    var anchorId: String
    /// Pointer in WORLD coordinates when the drag started: the translation is measured in world
    /// space, so panning or zooming during the drag keeps the cards under the pointer.
    var startPointer: CGPoint = .zero
    /// World translation.
    var translation: CGSize = .zero
    /// Column the cards will be dropped into, if any.
    var dropTarget: ColumnDropTarget?

    var idSet: Set<String> { Set(ids) }
}

struct ColumnDropTarget: Equatable {
    var columnId: String
    var index: Int
}

/// Marquee (rubber band) selection. The anchor is kept in WORLD coordinates (panning or zooming
/// during the gesture keeps the selected area attached to the board); the pointer is in screen
/// coordinates.
struct MarqueeState: Equatable {
    var startWorld: CGPoint
    var current: CGPoint
    /// Selection before the marquee started (kept when shift is held).
    var baseSelection: [String]

    /// Rectangle in screen coordinates for `viewport`.
    func screenRect(in viewport: Viewport) -> CGRect {
        let start = viewport.toScreen(startWorld)
        return CGRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(current.x - start.x), height: abs(current.y - start.y))
    }

    /// Selected area in world coordinates.
    func worldRect(in viewport: Viewport) -> CGRect {
        let end = viewport.toWorld(current)
        return CGRect(x: min(startWorld.x, end.x), y: min(startWorld.y, end.y),
                      width: abs(end.x - startWorld.x), height: abs(end.y - startWorld.y))
    }
}

/// Connection being created by dragging from a card's right-edge dot.
struct ConnectDragState: Equatable {
    var fromId: String
    /// Pointer in screen coordinates.
    var pointer: CGPoint
    /// Card under the pointer (highlighted with a dashed outline).
    var targetId: String?
}

/// What a resize changes.
enum ResizeMode: Equatable {
    /// Width (and the height of a shape): every card but free text.
    case size
    /// Free text, bottom-right handle: its letters and its width together (`TextScale`), as in Excalidraw.
    case scale
    /// Free text, left-edge handle: only the width its text wraps at; the right edge stays.
    case wrap
}

/// Resize in progress (bottom-right handle, or the left-edge handle of free text).
struct ResizeState: Equatable {
    var id: String
    var startWidth: CGFloat
    var width: CGFloat
    /// Pointer x in WORLD coordinates when the resize started (nil: translations are used).
    var startPointerX: CGFloat?
    /// Elements also change their height: the one at the start, the current one and the pointer y (world).
    var startHeight: CGFloat?
    var height: CGFloat?
    var startPointerY: CGFloat?
    var mode: ResizeMode = .size
    /// `.scale`: size of the letters at the start and the one shown (nil = the default).
    var startFontSize: Double?
    var fontSize: Double?
    /// `.scale`: how much the card grew (a stored height grows by it).
    var factor: CGFloat = 1
    /// `.wrap`: left edge (world) at the start and the one shown.
    var startX: CGFloat = 0
    var x: CGFloat?
}

/// Arrow-key nudges not yet saved: shown immediately, persisted as ONE batch once the keys rest.
struct NudgeState: Equatable {
    var ids: [String]
    var offset: CGSize
}

/// Inline text editing of a card.
struct EditingState: Equatable {
    enum Mode: Equatable {
        /// Markdown text of a note.
        case noteText
        /// Title of a column or board card.
        case title
    }

    var itemId: String
    var mode: Mode
    var text: String
    var original: String
    /// The card was created by this gesture (an empty new note is removed on commit).
    var creationBatchId: String?
    /// The editor starts with its text selected, so that typing replaces it.
    var selectsAll = false
}

/// Inline editing of a connection label.
struct LabelEditingState: Equatable {
    var connectionId: String
    var text: String
    var original: String
}

/// Temporary highlight of a card (item references "center and flash").
struct FlashState: Equatable {
    var itemId: String
    var startedAt: Date

    /// 1.8 s. UI tests (`LIENZO_EXPOSE_TIMINGS=1`) may lengthen it with `LIENZO_FLASH_DURATION` (seconds, ≤ 60):
    /// XCUITest polls the accessibility tree about once a second, so CA9 could otherwise never see the outline.
    static let duration: TimeInterval = {
        let env = ProcessInfo.processInfo.environment
        if env["LIENZO_EXPOSE_TIMINGS"] == "1", let raw = env["LIENZO_FLASH_DURATION"], let seconds = TimeInterval(raw),
           seconds > 0, seconds <= 60 {
            return seconds
        }
        return 1.8
    }()
}

/// Placeholder drawn while a pasted or dropped image URL is being downloaded. The image card is created
/// in one batch once the data arrives. (Links are created at once and show their own loading state.)
struct PendingCard: Identifiable, Equatable {
    let id: UUID
    var boardId: String
    /// World frame of the placeholder.
    var frame: CGRect
    var label: String
}

/// `[[` autocomplete in the note editor: the text typed after `[[` and where it is.
struct WikiAutocompleteState: Equatable {
    var itemId: String
    /// Text between `[[` and the caret.
    var query: String
    /// UTF-16 range of `[[query` in the note text (replaced on acceptance).
    var range: NSRange
    /// Caret rectangle in the note editor's coordinates (unscaled screen points).
    var caretRect: CGRect
    /// Highlighted suggestion.
    var selectedIndex: Int = 0
}

/// What the canvas renders of the board's cards (CA6): the world rectangle whose cards are rendered,
/// whether it is zoomed far out and the image resolution bucket. Separate from the viewport so that a pan or zoom step
/// that stays inside the rendered area does not touch the cards at all.
struct CardRenderState: Equatable {
    /// World rectangle whose cards are rendered (`CardCulling`); `.null` before the canvas has a size.
    var cullRect: CGRect
    /// Zoomed far out (`farScale`): handles, which keep their on-screen size, would cover the cards.
    var isFar: Bool
    /// `CardScale.media` of the zoom: resolution of preview images.
    var mediaScale: CGFloat

    static let empty = CardRenderState(cullRect: .null, isFar: false, mediaScale: 1)

    /// Screen points rendered beyond each edge of the canvas, so that pan steps and zoom-out steps (a ⌘−
    /// step grows the visible area by 12.5 % per side) usually stay inside the rendered area.
    static let margin: CGFloat = 480
    /// The visible area grown by this many screen points must stay inside the rendered rectangle;
    /// otherwise it is replaced at once.
    static let guardBand: CGFloat = 32
    /// After the viewport has been still this long, the rendered rectangle is re-centered when needed.
    static let settleDelay: TimeInterval = 0.25
    /// Below this zoom cards have no connect dot nor resize grip. Their content never depends on the zoom.
    static let farScale: CGFloat = 0.4

    static func next(after current: CardRenderState, viewport: Viewport, canvasSize: CGSize, recenter: Bool) -> CardRenderState {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return current }
        let scale = max(viewport.scale, 0.01)
        var next = current
        next.isFar = viewport.scale < farScale
        next.mediaScale = CardScale.media(viewport.scale)
        let fresh = CardCulling.rect(viewport: viewport, canvasSize: canvasSize, margin: 2 * margin)
        let visible = viewport.visibleWorldRect(in: canvasSize)
        let guarded = visible.insetBy(dx: -guardBand / scale, dy: -guardBand / scale)
        if current.cullRect.isNull || !current.cullRect.contains(guarded) {
            next.cullRect = fresh
        } else if recenter {
            // Off-center (less than half the margin left on a side) or far larger than needed (zoomed in).
            let half = visible.insetBy(dx: -margin / 2 / scale, dy: -margin / 2 / scale)
            let tooBig = current.cullRect.width * current.cullRect.height > 2.5 * fresh.width * fresh.height
            if !current.cullRect.contains(half) || tooBig { next.cullRect = fresh }
        }
        return next
    }
}

/// Per-window canvas state: viewport, selection and transient interactions.
@Observable
final class CanvasModel {
    /// Screen position of the world origin (`viewport.offset`), observed on its own.
    private(set) var viewportOffset = Viewport().offset
    /// Zoom (`viewport.scale`), observed on its own: views that only depend on the zoom (card chrome
    /// that keeps a constant on-screen size) are not re-evaluated by panning.
    private(set) var zoomScale = Viewport().scale

    /// The canvas transform. Setting it only notifies observers of the parts that changed.
    var viewport: Viewport {
        get { Viewport(offset: viewportOffset, scale: zoomScale) }
        set {
            let changed = newValue != viewport
            if newValue.offset != viewportOffset { viewportOffset = newValue.offset }
            if newValue.scale != zoomScale { zoomScale = newValue.scale }
            if changed { viewportDidChange() }
        }
    }
    /// Size of the canvas view in points (0 until the first layout).
    var canvasSize: CGSize {
        get { canvasSizeStorage }
        set {
            guard newValue != canvasSizeStorage else { return }
            canvasSizeStorage = newValue
            viewportDidChange()
        }
    }
    private var canvasSizeStorage: CGSize = .zero

    /// What the cards layer renders (`CardRenderState`). It changes only when the visible area leaves the
    /// rendered rectangle or `isFar` changes, and, once the viewport has been still for
    /// `CardRenderState.settleDelay`, to re-center the rectangle: most pan / zoom steps leave it untouched.
    private(set) var cardRender = CardRenderState.empty
    @ObservationIgnored private var settleGeneration = 0
    /// Height at the bottom of the canvas covered by an on-screen keyboard (iPad; 0 on macOS).
    var occludedBottom: CGFloat = 0

    /// Selected cards (set for lookups, order of selection for "Conectar").
    private(set) var selection: Set<String> = []
    private(set) var selectionOrder: [String] = []
    var selectedConnectionId: String?

    var drag: CardDragState?
    var marquee: MarqueeState?
    var connectDrag: ConnectDragState?
    var resize: ResizeState?
    /// Bend of the selected connection being dragged.
    var bend: ConnectionBendState?
    var nudge: NudgeState?
    /// Card (or connection being bent) whose drag or resize was cancelled with ⎋: its gesture is ignored until it ends.
    var cancelledGestureId: String?
    /// iPad: two fingers touched the canvas. One-finger gestures (move, resize, connect, bend) are ignored until
    /// a new touch starts with no finger down, whichever finger they follow and even if they begin later.
    @ObservationIgnored var isMultiTouch = false
    var editing: EditingState?
    var labelEditing: LabelEditingState?
    /// Card under the pointer (macOS and iPad pointer): its connect dot is shown. See `AppModel.canvasHovered`.
    var hoveredCardId: String?
    var flash: FlashState?
    /// Space bar held (or middle button): background drags pan instead of selecting.
    var isPanning = false
    /// Video card whose inline YouTube player is open.
    var playingVideoId: String?
    /// Placeholders of cards being created from pasted / dropped image URLs (downloaded before the write).
    var pendingCards: [PendingCard] = []
    /// Link / video cards whose preview (title, image, site icon) is being fetched: they show a loading
    /// state until `AppModel.finishLinkPreviews` writes it.
    var loadingPreviews: Set<String> = []
    /// `[[` suggestions while editing a note.
    var wikiAutocomplete: WikiAutocompleteState?
    /// Bottom-right overview of the board.
    var showsMinimap = true

    /// Viewport of every visited board (restored when coming back).
    @ObservationIgnored var savedViewports: [String: Viewport] = [:]

    var isInteracting: Bool { drag != nil || marquee != nil || connectDrag != nil || resize != nil || bend != nil }

    // MARK: Rendered cards

    private func viewportDidChange() {
        updateCardRender(recenter: false)
        settleGeneration += 1
        let generation = settleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + CardRenderState.settleDelay) { [weak self] in
            guard let self, self.settleGeneration == generation else { return }
            self.updateCardRender(recenter: true)
        }
    }

    /// Recomputes `cardRender`. Without `recenter` the rectangle is only replaced when the visible area (plus
    /// a small guard band) is no longer inside it; with it, also when it is off-center or much larger than
    /// needed.
    func updateCardRender(recenter: Bool) {
        let next = CardRenderState.next(after: cardRender, viewport: viewport, canvasSize: canvasSize, recenter: recenter)
        if next != cardRender { cardRender = next }
    }

    // MARK: Selection

    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    func select(_ id: String) {
        selection = [id]
        selectionOrder = [id]
        selectedConnectionId = nil
    }

    func setSelection(_ ids: [String]) {
        var seen = Set<String>()
        let ordered = ids.filter { seen.insert($0).inserted }
        if ordered != selectionOrder {
            selectionOrder = ordered
            selection = seen
        }
        if !ordered.isEmpty { selectedConnectionId = nil }
    }

    func addToSelection(_ id: String) {
        guard !selection.contains(id) else { return }
        selection.insert(id)
        selectionOrder.append(id)
        selectedConnectionId = nil
    }

    func toggleSelection(_ id: String) {
        if selection.contains(id) {
            selection.remove(id)
            selectionOrder.removeAll { $0 == id }
        } else {
            addToSelection(id)
        }
    }

    func clearSelection() {
        if !selection.isEmpty || !selectionOrder.isEmpty {
            selection = []
            selectionOrder = []
        }
        selectedConnectionId = nil
    }

    func selectConnection(_ id: String) {
        clearSelection()
        selectedConnectionId = id
    }

    /// Drops selected ids that no longer exist.
    func pruneSelection(items live: Set<String>, connections liveConnections: Set<String>) {
        let kept = selectionOrder.filter(live.contains)
        if kept != selectionOrder { setSelection(kept) }
        if let c = selectedConnectionId, !liveConnections.contains(c) { selectedConnectionId = nil }
    }

    /// Clears every transient interaction (board switch).
    func resetInteractions() {
        drag = nil
        marquee = nil
        connectDrag = nil
        resize = nil
        bend = nil
        cancelledGestureId = nil
        editing = nil
        labelEditing = nil
        flash = nil
        isPanning = false
        playingVideoId = nil
        wikiAutocomplete = nil
    }

    // MARK: Viewport helpers

    /// World point at the center of the canvas.
    var visibleCenter: CGPoint {
        viewport.toWorld(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
    }

    var screenCenter: CGPoint { CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2) }
}
