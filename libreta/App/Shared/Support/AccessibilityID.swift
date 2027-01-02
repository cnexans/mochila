import Foundation

/// Accessibility identifiers queried by the XCUITest suites (macOS and iPad). Keep them stable: tests match them
/// by string. Spanish accessibility *labels* are set next to each control; these identifiers are never shown.
enum AccessibilityID {
    // MARK: Library
    static let library = "library"
    static let libraryGrid = "library.grid"
    static let libraryEmpty = "library.empty"
    static let libraryTitle = "library.title"
    static let librarySidebarToggle = "library.sidebarToggle"
    static let librarySearch = "library.search"
    static let librarySort = "library.sort"
    static let libraryNew = "library.new"
    static let libraryNewNotebook = "library.new.notebook"
    static let libraryNewFolder = "library.new.folder"
    static let libraryImportPDF = "library.new.importPDF"
    static let libraryImportLibreta = "library.new.importLibreta"
    static func notebook(_ id: String) -> String { "notebook.\(id)" }
    /// The cover image of a notebook cell; its accessibility value is `design|color|showTitle`.
    static func notebookCover(_ id: String) -> String { "notebook.\(id).cover" }
    static func folderChip(_ id: String) -> String { "folderChip.\(id)" }
    static func searchHit(_ index: Int) -> String { "search.hit.\(index)" }
    static let searchResults = "search.results"
    static func trashNotebook(_ id: String) -> String { "trash.notebook.\(id)" }
    static func trashFolder(_ id: String) -> String { "trash.folder.\(id)" }
    static func trashPageName(_ id: String) -> String { "trash.page.\(id)" }
    static func trashRestore(_ id: String) -> String { "trash.restore.\(id)" }
    static func trashDelete(_ id: String) -> String { "trash.delete.\(id)" }

    // Sidebar
    static let sidebarAll = "sidebar.all"
    static let sidebarFavorites = "sidebar.favorites"
    static let sidebarRecents = "sidebar.recents"
    static let sidebarTrash = "sidebar.trash"
    /// «Biblioteca local de este dispositivo · Sincronización desactivada…» (or the sync state) under the sidebar.
    static let sidebarFooter = "sidebar.footer"
    /// The «Portada» tile above the page thumbnails (opens «Cambiar portada»).
    static let thumbnailCover = "thumbnails.cover"
    static func sidebarFolder(_ id: String) -> String { "sidebar.folder.\(id)" }

    // Prompts (rename, new folder, move)
    static let promptField = "prompt.field"
    static let promptConfirm = "prompt.confirm"
    static let promptCancel = "prompt.cancel"
    static func moveTarget(_ id: String?) -> String { "move.target.\(id ?? "root")" }

    // MARK: New notebook sheet
    static let newNotebookSheet = "newNotebook"
    static let newNotebookTitle = "newNotebook.title"
    static let newNotebookCreate = "newNotebook.create"
    static let newNotebookCancel = "newNotebook.cancel"
    static let newNotebookShowTitle = "newNotebook.showTitle"
    static let newNotebookPhoto = "newNotebook.photo"
    static let newNotebookPreview = "newNotebook.preview"
    static func cover(_ design: String) -> String { "newNotebook.cover.\(design)" }
    static func coverColor(_ index: Int) -> String { "newNotebook.coverColor.\(index)" }
    static func template(_ template: String) -> String { "newNotebook.template.\(template)" }
    static func paperColor(_ color: String) -> String { "newNotebook.paperColor.\(color)" }
    static func paperSize(_ size: String) -> String { "newNotebook.size.\(size)" }
    static func orientation(_ o: String) -> String { "newNotebook.orientation.\(o)" }

    // MARK: Editor
    static let editor = "editor"
    static let editorBack = "editor.back"
    static let editorTitle = "editor.title"
    static let editorPageLabel = "editor.pageLabel"
    static let editorUndo = "editor.undo"
    static let editorRedo = "editor.redo"
    static let editorThumbnails = "editor.thumbnails"
    static let editorSearch = "editor.search"
    static let editorAddPage = "editor.addPage"
    static let editorExport = "editor.export"
    static let editorInsertPDF = "editor.insertPDF"
    static let editorMore = "editor.more"
    static let canvas = "canvas"
    static func page(_ number: Int) -> String { "page.\(number)" }
    static let zoomLabel = "canvas.zoom"
    static let inputHint = "canvas.hint"
    static func tool(_ name: String) -> String { "tool.\(name)" }
    static func width(_ index: Int) -> String { "width.\(index)" }
    static func color(_ index: Int) -> String { "color.\(index)" }
    static let trashEmpty = "trash.empty"
    static let thumbnailsFilter = "thumbnails.filter"
    static let trashConfirm = "trash.confirm"
    static let palette = "color.palette"
    static func paletteColor(_ index: Int) -> String { "palette.\(index)" }
    static func favoritePen(_ index: Int) -> String { "pen.\(index)" }
    static let saveFavoritePen = "pen.save"
    static func eraserMode(_ mode: String) -> String { "eraser.mode.\(mode)" }
    static func eraserSize(_ size: String) -> String { "eraser.size.\(size)" }
    static func lassoMode(_ mode: String) -> String { "lasso.mode.\(mode)" }
    static func lassoFilter(_ name: String) -> String { "lasso.filter.\(name)" }
    static let highlighterStraight = "highlighter.straight"
    static let textSnapToRules = "tool.text.snapToRules"
    static func shapeKind(_ kind: String) -> String { "shape.\(kind)" }

    // Selection menu
    static let selectionMenu = "selection.menu"
    static func selectionAction(_ name: String) -> String { "selection.\(name)" }
    static let selectionBox = "selection.box"

    // Text editing
    static let textEditor = "text.editor"
    static let textDone = "text.done"

    // Thumbnails sidebar
    static let thumbnails = "thumbnails"
    static func thumbnail(_ number: Int) -> String { "thumbnail.\(number)" }

    // Page / paper sheets
    static let paperSheet = "paper.sheet"
    static func paperScope(_ scope: String) -> String { "paper.scope.\(scope)" }
    /// Heading of a section of templates in the pickers (`PaperGroup`).
    static func paperGroup(_ group: String) -> String { "paper.group.\(group)" }
    static func paperTemplate(_ template: String) -> String { "paper.template.\(template)" }
    static func paperColorOption(_ color: String) -> String { "paper.color.\(color)" }
    static let paperApply = "paper.apply"
    static let paperMargin = "paper.margin"

    // Crop sheet
    static let cropSheet = "crop.sheet"
    static func cropInset(_ edge: String) -> String { "crop.\(edge)" }
    static let cropApply = "crop.apply"

    // Errors / notices
    static let errorBanner = "error.banner"
    static let noticeBanner = "notice.banner"
    /// Background PDF export: the progress banner and its «Cancelar».
    static let exportProgress = "export.progress"
    static let exportCancel = "export.cancel"
    static let warningBanner = "warning.banner"
    static let progressBanner = "progress.banner"
}
