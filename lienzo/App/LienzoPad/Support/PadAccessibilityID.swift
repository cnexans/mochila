import Foundation

/// Accessibility identifiers that exist only in the iPad app (the rest are shared with macOS in
/// App/Shared/Support/AccessibilityID.swift). Keep them stable: LienzoPadUITests query them.
extension AccessibilityID {
    // Canvas
    static let padCanvasInput = "canvas.input"
    static let padTouchModeBanner = "canvas.touchMode"
    static let padTouchModeDone = "canvas.touchMode.done"

    // Toolbar
    static let padToolbarMore = "toolbar.more"
    static let padToolbarImportArchive = "toolbar.importArchive"
    static let padToolbarExport = "toolbar.export"
    static let padToolbarImageFiles = "toolbar.imageFiles"
    static let padToolbarMultiSelect = "toolbar.multiSelect"
    static let padBreadcrumbMenu = "breadcrumb.menu"

    // Sidebar
    static let padSidebarRenameAlertField = "sidebar.renameAlert.field"
    static let padSidebarFolderRenameAlertField = "sidebar.folderRenameAlert.field"
    static let padSidebarLibraryFooter = "sidebar.libraryFooter"

    // Export
    static let padExportWithChildren = "export.withChildren"
    static let padExportOnlyBoard = "export.onlyBoard"
    static let padShareSheet = "share.sheet"
}
