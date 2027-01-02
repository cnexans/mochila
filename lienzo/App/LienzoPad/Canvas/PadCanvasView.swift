import LienzoCore
import SwiftUI

/// The iPad canvas: the shared layers (cards, connections, editors, player, minimap) over the UIKit
/// input layer (`CanvasInputLayer`: pinch, two-finger pan, taps, keyboard). Drops from Files,
/// Photos and Safari (Split View / Slide Over) become cards at the drop point.
struct PadCanvasView: View {
    @Environment(AppModel.self) private var app
    @State private var isDropTargeted = false
    @State private var lastKeyboardFrame: CGRect?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                DotGridLayer()
                CanvasInputLayer(app: app)
                CanvasContentLayers()
                PendingCardsLayer()
                VideoPlayerLayer()
                MarqueeOverlay()
                ConnectionHandlesLayer()
                InlineEditorsLayer()
                EmptyBoardHint()
                EmptyBoardTemplates()
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .coordinateSpace(name: CanvasSpace.name)
            .clipped()
            .onDrop(of: PasteboardReader.dropTypes, isTargeted: $isDropTargeted) { providers, location in
                app.handleDrop(providers: providers, at: location)
            }
            .overlay { if isDropTargeted { DropHighlight() } }
            .onAppear { updateSize(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateSize(size) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                revealEditor(above: note, canvasFrame: geometry.frame(in: .global))
            }
            .onChange(of: app.canvas.editing?.itemId) { _, id in
                if id != nil, let lastKeyboardFrame { revealEditor(keyboard: lastKeyboardFrame, canvasFrame: geometry.frame(in: .global)) }
            }
        }
        // The on-screen keyboard must not resize the canvas (it would move every card); the editor
        // is scrolled into view instead (`revealEditor`).
        .ignoresSafeArea(.keyboard)
        .background(Theme.canvasBackground)
        .overlay(alignment: .bottomLeading) { ZoomControl().padding(12) }
        .overlay(alignment: .bottomTrailing) { MinimapView().padding(12) }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                TouchModeBanner()
                ConnectionFormBar()
            }
            .padding(.top, 10)
        }
        .environment(\.openURL, OpenURLAction { url in
            app.openNoteLink(url) ? .handled : .systemAction
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lienzo")
        .accessibilityIdentifier(AccessibilityID.canvas)
    }

    /// Pans the canvas so the card being edited stays above the on-screen keyboard (no-op with a
    /// hardware keyboard: the software keyboard frame is then off-screen or tiny).
    private func revealEditor(above note: Notification, canvasFrame: CGRect) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        lastKeyboardFrame = frame
        let covered = max(0, canvasFrame.maxY - frame.minY)
        app.canvas.occludedBottom = frame.height > 120 ? min(covered, canvasFrame.height) : 0
        revealEditor(keyboard: frame, canvasFrame: canvasFrame)
    }

    private func revealEditor(keyboard: CGRect, canvasFrame: CGRect) {
        guard let id = app.canvas.editing?.itemId, let world = app.displayFrame(id) else { return }
        let keyboardTop = keyboard.minY - canvasFrame.minY
        guard keyboard.height > 120, keyboardTop < canvasFrame.height else { return }
        let card = app.canvas.viewport.toScreen(world)
        let visibleHeight = keyboardTop - 16
        let overflow = min(card.maxY, card.minY + visibleHeight * 0.8) - visibleHeight
        guard overflow > 0 else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            app.pan(by: CGSize(width: 0, height: -min(overflow, max(0, card.minY - 16))))
        }
    }

    private func updateSize(_ size: CGSize) {
        guard app.canvas.canvasSize != size else { return }
        app.canvas.canvasSize = size
        app.applyPendingViewport()
    }
}

/// Hint of the active touch mode ("Toca la tarjeta de origen") with a button to leave it.
private struct TouchModeBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let hint = app.pad.touchModeHint {
            HStack(spacing: 10) {
                Image(systemName: app.pad.isConnecting ? "arrow.triangle.branch" : "checkmark.circle")
                    .foregroundStyle(Theme.selection)
                Text(hint)
                    .font(.system(size: 13, weight: .medium))
                Button("Listo") { app.endTouchMode() }
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityIdentifier(AccessibilityID.padTouchModeDone)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.padTouchModeBanner)
        }
    }
}
