import Foundation

/// Accessibility identifiers of the "Guardar en Lienzo" Share Extension (used by LienzoPadUITests).
enum ShareAccessibilityID {
    static let view = "share.view"
    static let summary = "share.summary"
    static let search = "share.search"
    static func board(_ id: String) -> String { "share.board.\(id)" }
    static let save = "share.save"
    static let cancel = "share.cancel"
    static let error = "share.error"
    /// "Guardado. Obteniendo la vista previa…" while the link previews load after Guardar.
    static let fetchingPreviews = "share.fetchingPreviews"
    /// A shared file that is not saved (not an image Lienzo can show).
    static let unsupported = "share.unsupported"
}
