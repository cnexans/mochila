import SwiftUI
import UIKit

/// What a Pencil double tap or squeeze does (docs/SPEC.md «Tools» Previous tool, CA20), from the system's
/// `UIPencilInteraction.preferredTapAction` / `preferredSqueezeAction`.
enum PencilAction: Equatable {
    /// «Cambiar a la herramienta anterior».
    case previousTool
    /// «Cambiar a la goma»: Marcador libre's eraser while in Marcador libre (the sheet's Goma on a sheet), else the
    /// previous tool.
    case eraser
    /// «Mostrar paleta de colores» (and the Pencil Pro's contextual palette): the active tool's swatches.
    case palette
    case none

    static func from(_ preferred: UIPencilPreferredAction) -> PencilAction {
        switch preferred {
        case .switchPrevious: return .previousTool
        case .switchEraser: return .eraser
        case .showColorPalette: return .palette
        case .ignore: return .none
        default:
            if #available(iOS 17.5, *), preferred == .showContextualPalette { return .palette }
            return .none
        }
    }
}

/// Which tool set a Pencil action acts on (D33, D35) and what it does there.
@MainActor
enum PencilRouter {
    enum Target: Equatable { case book, sheet, none }

    /// The calco row while the calco is visible; the sheet when the notes panel is open and the pen last wrote
    /// there; else the book's tools. No reader: nothing.
    static func target(_ app: AppModel) -> Target {
        guard let reader = app.reader else { return .none }
        let notes = reader.notes
        if notes.calcoActive { return .sheet }
        if notes.visible && notes.lastInput == .sheet { return .sheet }
        return .book
    }

    @discardableResult
    static func perform(_ action: PencilAction, app: AppModel) -> Target {
        let t = target(app)
        guard let reader = app.reader, t != .none else { return .none }
        switch (action, t) {
        case (.previousTool, .book): reader.switchToPreviousTool()
        case (.previousTool, .sheet): reader.notes.switchToPreviousTool()
        case (.eraser, .book): reader.toggleEraser()
        case (.eraser, .sheet): reader.notes.toggleEraser()
        case (.palette, _): reader.showPalette = true
        default: return .none
        }
        return t
    }
}

/// Installs a `UIPencilInteraction` in the window (double tap, and squeeze on Apple Pencil Pro).
struct PencilInteractionHost: UIViewRepresentable {
    let app: AppModel

    func makeUIView(context: Context) -> PencilHostView { PencilHostView(app: app) }
    func updateUIView(_ v: PencilHostView, context: Context) { v.app = app }
}

final class PencilHostView: UIView, UIPencilInteractionDelegate {
    var app: AppModel
    private let interaction = UIPencilInteraction()

    init(app: AppModel) {
        self.app = app
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        interaction.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        interaction.view?.removeInteraction(interaction)
        window?.addInteraction(interaction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        MainActor.assumeIsolated { _ = PencilRouter.perform(.from(UIPencilInteraction.preferredTapAction), app: app) }
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        MainActor.assumeIsolated { _ = PencilRouter.perform(.from(UIPencilInteraction.preferredSqueezeAction), app: app) }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        if #available(iOS 17.5, *) { return }
        MainActor.assumeIsolated { _ = PencilRouter.perform(.from(UIPencilInteraction.preferredTapAction), app: app) }
    }
}
