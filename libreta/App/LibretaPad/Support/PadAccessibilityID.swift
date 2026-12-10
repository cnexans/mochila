import Foundation

/// Accessibility identifiers that only the iPad app has (the shared ones are in `AccessibilityID`). The UI tests
/// query them by string: keep them stable.
enum PadAccessibilityID {
    /// The scroll view of the pages (receives touches, pinch, the Pencil).
    static let canvasInput = "pad.canvas"
    static let fingerDrawing = "pad.fingerDrawing"
    static let paste = "pad.paste"
    static let selectAll = "pad.selectAll"
    static let fitWidth = "pad.fitWidth"
    static let changePaper = "pad.changePaper"
    static let insertPDF = "pad.insertPDF"
    static let rename = "pad.rename"
    static let imageFiles = "image.files"
    static let imagePhotos = "image.photos"
    static let imageCamera = "image.camera"
    static func export(_ kind: String) -> String { "export.\(kind)" }
    static let hoverCursor = "pad.hover"
    static let toolPalette = "pad.toolPalette"
    static let widthPopover = "pad.widthPopover"
    static let thumbnailsSelect = "thumbnails.select"
    static let cover = AccessibilityID.thumbnailCover
    /// The tool row's edge buttons when it scrolls («Más opciones» / «Volver al principio»).
    static let toolRowMore = "toolRow.more"
    static let toolRowBack = "toolRow.back"
}
