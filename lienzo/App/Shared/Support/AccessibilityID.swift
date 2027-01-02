import Foundation

/// Accessibility identifiers used by the XCUITest suite (docs/SPEC.md "Accessibility identifiers").
/// Keep them stable: tests query them by string.
enum AccessibilityID {
    // Canvas
    static let canvas = "canvas"
    static func card(_ id: String) -> String { "card.\(id)" }
    static func cardConnectHandle(_ id: String) -> String { "card.\(id).connectHandle" }
    static func cardResizeHandle(_ id: String) -> String { "card.\(id).resizeHandle" }
    /// Free text: left-edge handle that changes the width its text wraps at.
    static func cardWrapHandle(_ id: String) -> String { "card.\(id).wrapHandle" }
    static func cardTask(_ id: String, line: Int) -> String { "card.\(id).task.\(line)" }
    /// "Claude · hace N s" badge of a card recently changed by an agent (shown with the purple outline).
    static func cardAgentBadge(_ id: String) -> String { "card.\(id).agentBadge" }
    /// UI tests only (`LIENZO_EXPOSE_TIMINGS=1`): when the agent change of the card appeared on the canvas
    /// (unix seconds; `AgentShownAtProbe`).
    static func cardAgentShownAt(_ id: String) -> String { "card.\(id).agentShownAt" }
    /// Pulsing outline of a card that was navigated to (ref cards, search, deep links).
    static func cardFlash(_ id: String) -> String { "card.\(id).flash" }
    static func connection(_ id: String) -> String { "connection.\(id)" }
    /// Draggable point of the selected connection: a bend point, or the middle of a stretch.
    static func connectionHandle(_ id: String, vertex: Bool, index: Int) -> String {
        "connection.\(id).\(vertex ? "vertex" : "stretch").\(index)"
    }
    static let connectionFormBar = "connection.forms"
    /// Button of a `ConnectionPreset` (raw value).
    static func connectionForm(_ preset: String) -> String { "connection.form.\(preset)" }
    /// Adds another sticky note below the selected one.
    static func cardAddSticky(_ id: String) -> String { "card.\(id).addSticky" }
    static let noteEditor = "card.note.editor"
    static let titleEditor = "card.title.editor"
    static let connectionLabelEditor = "connection.label.editor"
    static let marquee = "canvas.marquee"
    static let emptyBoardHint = "canvas.emptyHint"
    static let zoomLabel = "canvas.zoom"
    static let zoomIn = "canvas.zoomIn"
    static let zoomOut = "canvas.zoomOut"
    static let zoomFit = "canvas.zoomFit"
    static let minimap = "canvas.minimap"
    /// Placeholder shown while a pasted / dropped image URL is being downloaded.
    static let pendingCard = "card.pending"

    // Rich cards
    static func cardPlay(_ id: String) -> String { "card.\(id).play" }
    static func cardOpenExternal(_ id: String) -> String { "card.\(id).openExternal" }
    static func cardImage(_ id: String) -> String { "card.\(id).image" }
    /// Link / video preview image, present only once the image is drawn (stored asset or remote fallback).
    static func cardPreviewImage(_ id: String) -> String { "card.\(id).preview" }
    /// Site icon of a link card without a preview image.
    static func cardSiteIcon(_ id: String) -> String { "card.\(id).siteIcon" }
    /// Title text of a link / video card.
    static func cardTitle(_ id: String) -> String { "card.\(id).title" }
    /// Loading state of a link / video card whose preview is being fetched.
    static func cardPreviewLoading(_ id: String) -> String { "card.\(id).previewLoading" }
    static func videoPlayer(_ id: String) -> String { "video.player.\(id)" }
    static let videoPlayerClose = "video.player.close"
    static let videoPlayerOpenYouTube = "video.player.openYouTube"
    static let videoPlayerWeb = "video.player.web"
    /// The "no se puede reproducir" overlay (error message + "Abrir en YouTube").
    static let videoPlayerFallback = "video.player.fallback"
    /// UI tests only (`LIENZO_EXPOSE_TIMINGS=1`): `loading` / `ready` / `playing` / `error:<code>` of the inline player.
    static let videoPlayerState = "video.player.state"

    // Wiki autocomplete
    static let wikiAutocomplete = "wikiAutocomplete"
    static func wikiAutocompleteBoard(_ id: String) -> String { "wikiAutocomplete.board.\(id)" }
    static let wikiAutocompleteCreate = "wikiAutocomplete.create"

    // Toolbar
    static let toolbarNewNote = "toolbar.newNote"
    static let toolbarNewLink = "toolbar.newLink"
    static let toolbarNewImage = "toolbar.newImage"
    static let toolbarNewVideo = "toolbar.newVideo"
    static let toolbarNewColumn = "toolbar.newColumn"
    static let toolbarElements = "toolbar.elements"
    static let elementsPanel = "elements.panel"
    static let elementsSearch = "elements.search"
    static func element(_ id: String) -> String { "elements.\(id)" }
    static let toolbarTemplates = "toolbar.templates"
    static let templatesPanel = "templates.panel"
    static let templatesSearch = "templates.search"
    static let templatesLanguage = "templates.language"
    static let templatesUseHere = "templates.useHere"
    static let templatesUseNew = "templates.useNew"
    static func templatesCategory(_ id: String) -> String { "templates.category.\(id)" }
    static func template(_ id: String) -> String { "template.\(id)" }
    static let canvasTemplates = "canvas.templates"
    static let canvasTemplatesAll = "canvas.templates.all"
    static func canvasTemplate(_ id: String) -> String { "canvas.template.\(id)" }
    static let toolbarNewBoard = "toolbar.newBoard"
    static let toolbarConnect = "toolbar.connect"
    static let toolbarTidyConnections = "toolbar.tidyConnections"
    static let toolbarAgentIndicator = "toolbar.agentIndicator"
    static let toolbarSearch = "toolbar.search"
    static let toolbarBoardInfo = "toolbar.boardInfo"
    static let toolbarActivity = "toolbar.activity"
    /// UI tests only (`LIENZO_EXPOSE_TIMINGS=1`): pan / zoom frame latencies (`RenderLatencyProbe`).
    static let canvasRenderLatency = "canvas.renderLatency"

    // Agent toast
    static let agentToast = "agentToast"
    static let agentToastShowChanges = "agentToast.showChanges"
    static let agentToastUndoAll = "agentToast.undoAll"
    static let agentToastAccept = "agentToast.accept"
    static let agentToastDiscard = "agentToast.discard"
    static let agentToastClose = "agentToast.close"

    // Inspector: "Este tablero"
    static let inspector = "inspector"
    static let inspectorTabPicker = "inspector.tabs"
    static let boardInfoPanel = "boardInfo"
    static let boardInfoPath = "boardInfo.path"
    static let boardInfoId = "boardInfo.id"
    static let boardInfoCopyId = "boardInfo.copyId"
    static func boardInfoChild(_ id: String) -> String { "boardInfo.child.\(id)" }
    static func boardInfoBacklink(_ index: Int) -> String { "boardInfo.backlink.\(index)" }
    static func boardInfoLinksTo(_ id: String) -> String { "boardInfo.linksTo.\(id)" }

    // Inspector: activity
    static let activityPanel = "activity"
    static let activityScope = "activity.scope"
    static let activityPermission = "activity.permission"
    static let activityPendingHeader = "activity.pendingHeader"
    static func activityBatch(_ id: String) -> String { "activity.batch.\(id)" }
    static func activityUndoBatch(_ id: String) -> String { "activity.undoBatch.\(id)" }
    static func activityAccept(_ id: String) -> String { "activity.accept.\(id)" }
    static func activityDiscard(_ id: String) -> String { "activity.discard.\(id)" }
    static func activityChanges(_ id: String) -> String { "activity.changes.\(id)" }
    static func activityImportedFrom(_ id: String) -> String { "activity.importedFrom.\(id)" }

    // Palette (⌘F search, ⌘K quick palette, ⌘O go to board)
    static let palette = "palette"
    static let paletteField = "palette.field"
    static let paletteScope = "palette.scope"
    static func paletteResult(_ index: Int) -> String { "palette.result.\(index)" }

    // Breadcrumb / navigation
    static let breadcrumb = "breadcrumb"
    static let breadcrumbBack = "breadcrumb.back"
    static let breadcrumbForward = "breadcrumb.forward"
    static let breadcrumbParent = "breadcrumb.parent"
    static func breadcrumbSegment(_ boardId: String) -> String { "breadcrumb.segment.\(boardId)" }

    // Sidebar
    static let sidebar = "sidebar"
    /// «Papelera» of synchronized deletions in the sidebar (placeholder until M28/M30) and its screen.
    static let sidebarSyncTrash = "sidebar.syncTrash"
    static let syncTrash = "sync.trash"
    static func sidebarBoard(_ id: String) -> String { "sidebar.board.\(id)" }
    static let sidebarNewBoard = "sidebar.newBoard"
    static let sidebarRenameField = "sidebar.renameField"
    static let sidebarBoardMap = "sidebar.boardMap"
    static let sidebarBoardMapToggle = "sidebar.boardMap.toggle"
    static func sidebarBoardMapNode(_ id: String) -> String { "sidebar.boardMap.node.\(id)" }
    // Folders and «Mover a…» (docs/SPEC.md «Folders»)
    static func sidebarFolder(_ id: String) -> String { "sidebar.folder.\(id)" }
    static let sidebarNewFolder = "sidebar.newFolder"
    static let sidebarFolderRenameField = "sidebar.folderRenameField"
    static let sidebarRoot = "sidebar.root"
    static let sidebarMenuMoveTo = "sidebar.menu.moveTo"
    static let moveToSheet = "moveTo.sheet"
    static let moveToCancel = "moveTo.cancel"
    static func moveToDestination(_ id: String) -> String { "moveTo.destination.\(id)" }
    static let moveToRoot = "moveTo.destination.root"

    // Sheets / misc
    static let urlSheetField = "sheet.url.field"
    static let urlSheetConfirm = "sheet.url.confirm"
    static let urlSheetCancel = "sheet.url.cancel"
    static let emptyLibraryCreateBoard = "emptyLibrary.createBoard"
    static let statusMessage = "statusMessage"
    /// "Incluir sub-tableros" checkbox in the export save panel.
    static let exportIncludeChildren = "export.includeChildren"
}
