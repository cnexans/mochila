import Foundation
import LienzoCore
import Observation
import UIKit

/// iPad-only UI state owned by `AppModel.pad`: system pickers, share sheet, Quick Look and the
/// touch modes that replace mouse-only gestures (connect by tapping two cards, multi-select by
/// tapping cards). Everything that writes still goes through `AppModel`.
@Observable
@MainActor
final class PadState {
    /// System picker to present.
    enum Picker: String, Identifiable {
        /// Photos library (PhotosPicker).
        case photos
        /// Image files from Files.
        case imageFiles
        /// `.lienzo` archives from Files.
        case archives

        var id: String { rawValue }
    }

    /// Touch modes started from the toolbar or the card menu.
    enum TouchMode: Equatable {
        case normal
        /// "Conectar": tap the source card, then the target card.
        case connect(sourceId: String?)
        /// "Seleccionar varias": taps toggle cards in the selection.
        case multiSelect
    }

    /// A file handed to the share sheet (export) or shown with Quick Look.
    struct FileItem: Identifiable, Equatable {
        let id = UUID()
        var url: URL
        var title: String
    }

    /// Export waiting for the "Incluir sub-tableros" choice.
    struct ExportRequest: Identifiable, Equatable {
        let id = UUID()
        var boardId: String
        var title: String
        var format: ExportFormat
        var hasChildren: Bool
    }

    var picker: Picker?
    var touchMode: TouchMode = .normal
    var share: FileItem?
    var exportRequest: ExportRequest?
    var quickLook: URL?
    /// Board being renamed from the sidebar (alert with a text field).
    var renamingBoard: Board?
    var renameDraft = ""
    /// Folder being renamed from the sidebar (same alert flow as boards).
    var renamingFolder: Folder?
    /// Modifier keys held on a hardware keyboard (reported by the canvas key view).
    var heldModifiers: UIKeyModifierFlags = []
    /// Bumped when the export file is ready (UI tests read `exportedFileURL`).
    private(set) var lastExportURL: URL?

    func noteExported(_ url: URL) { lastExportURL = url }

    var isConnecting: Bool { if case .connect = touchMode { return true } else { return false } }
    var connectSourceId: String? { if case .connect(let id) = touchMode { return id } else { return nil } }

    /// Banner text for the active touch mode.
    var touchModeHint: String? {
        switch touchMode {
        case .normal: return nil
        case .connect(nil): return "Toca la tarjeta de origen"
        case .connect: return "Ahora toca la tarjeta de destino"
        case .multiSelect: return "Toca tarjetas para añadirlas o quitarlas de la selección"
        }
    }
}
