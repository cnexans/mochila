import Foundation

/// Accessibility identifiers the UI tests query (single source of truth, compiled into the app and the UI tests).
/// Labels are Spanish and user-facing; identifiers are stable and never shown.
enum AXID {
    // Library
    static let libraryWindow = "library.window"
    static let header = "library.header"
    static let bookCount = "library.bookCount"
    static let viewFocus = "library.view.focus"
    static let viewGrid = "library.view.grid"
    static let typeFilter = "library.filter.type"
    static let searchField = "library.search"
    static let loadButton = "library.load"
    static let settingsButton = "library.settings"
    static let continueRow = "library.continue"
    static func continueCard(_ id: String) -> String { "library.continue.\(id)" }
    static let chipAll = "chip.all"
    static func chipCategory(_ id: String) -> String { "chip.category.\(id)" }
    static let chipGuides = "chip.guides"
    static func chipLength(_ l: String) -> String { "chip.length.\(l)" }
    static let chipCategories = "chip.categories"
    static let chipTags = "chip.tags"
    static let chipSort = "chip.sort"
    static func chipActiveTag(_ t: String) -> String { "chip.activeTag.\(t)" }
    static let viewToggle = "library.view.toggle"
    static let chipNewCategory = "chip.newCategory"
    static let carousel = "focus.carousel"
    static let focusTitle = "focus.title"
    static let focusRead = "focus.read"
    static let focusFicha = "focus.ficha"
    static let focusPrev = "focus.prev"
    static let focusNext = "focus.next"
    static let focusCounter = "focus.counter"
    static func gridItem(_ id: String) -> String { "grid.\(id)" }
    static let shelf = "shelf"
    static func shelfItem(_ id: String) -> String { "shelf.\(id)" }
    static let shelfCard = "shelf.card"
    static let shelfCardTitle = "shelf.card.title"
    static let shelfCardRead = "shelf.card.read"
    static let shelfCardFicha = "shelf.card.ficha"
    static let shelfCardMore = "shelf.card.more"
    static let shelfCardClose = "shelf.card.close"
    static let emptyLibrary = "library.empty"
    static let noMatches = "library.noMatches"
    static let searchResults = "search.results"
    static func searchBook(_ id: String) -> String { "search.book.\(id)" }
    static func searchHit(_ i: Int) -> String { "search.hit.\(i)" }
    static let searchMore = "search.more"
    static let banner = "banner"
    static let bannerUndo = "banner.undo"
    // Import
    static let importSheet = "import.sheet"
    static let importHeader = "import.header"
    static func importRow(_ i: Int) -> String { "import.row.\(i)" }
    static let importCancel = "import.cancel"
    static let importDone = "import.done"
    static let importToggleList = "import.toggleList"
    // Ficha
    static let ficha = "ficha"
    static let fichaTitle = "ficha.title"
    static let fichaAuthor = "ficha.author"
    static let fichaYear = "ficha.year"
    static let fichaPublisher = "ficha.publisher"
    static let fichaISBN = "ficha.isbn"
    static let fichaLanguage = "ficha.language"
    static let fichaTags = "ficha.tags"
    static let fichaTagInput = "ficha.tags.input"
    static func fichaTagSuggestion(_ i: Int) -> String { "ficha.tags.suggestion.\(i)" }
    static let fichaSubject = "ficha.subject"
    static func fichaCategory(_ id: String) -> String { "ficha.category.\(id)" }
    static let fichaSave = "ficha.save"
    static let fichaSkip = "ficha.skip"
    static let fichaClose = "ficha.close"
    static let fichaMore = "ficha.more"
    static let fichaEdit = "ficha.edit"
    static let fichaRead = "ficha.read"
    static let fichaLibreta = "ficha.libreta"
    static let fichaExport = "ficha.export"
    static let fichaDelete = "ficha.delete"
    static let fichaCoverBook = "ficha.cover.book"
    static let fichaCoverGenerated = "ficha.cover.generated"
    static func fichaSwatch(_ id: String) -> String { "ficha.swatch.\(id)" }
    static let fichaShowAuthor = "ficha.showAuthor"
    static let fichaCover = "ficha.cover"
    static let fichaSaveAs = "ficha.saveAs"
    // Reader
    static let reader = "reader"
    static let readerOpening = "reader.opening"
    static let readerBack = "reader.back"
    static let readerTitle = "reader.title"
    static let readerLocation = "reader.location"
    static let readerTOC = "reader.toc"
    static let readerSearch = "reader.search"
    static let readerBookmark = "reader.bookmark"
    static let readerSendPage = "reader.sendPage"
    static let readerNotes = "reader.notes"
    static let readerMore = "reader.more"
    static func readerPage(_ n: Int) -> String { "reader.page.\(n)" }
    static let readerEPUB = "reader.epub"
    static func readerRibbon(_ n: Int) -> String { "reader.ribbon.\(n)" }
    static let readerScrubber = "reader.scrubber"
    static let scrubber = "reader.scrubber.slider"
    static let readerScrubberLabel = "reader.scrubber.label"
    static let readerBackPill = "reader.backPill"
    static func tool(_ name: String) -> String { "reader.tool.\(name)" }
    static func swatch(_ name: String) -> String { "reader.swatch.\(name)" }
    static let toolHint = "reader.tool.hint"
    /// The active tool's swatch button when the options are collapsed (narrow tool rows).
    static let toolOptions = "reader.tool.options"
    /// The sheet tools' swatch button when the colours are collapsed (narrow notes panel / calco row).
    static let sheetColors = "notes.colors"
    /// «Nueva hoja en p. …» in the calco row.
    static let calcoNewSheet = "calco.newsheet"
    static let readerUndo = "reader.undo"
    static let readerRedo = "reader.redo"
    static let sidePanel = "reader.panel"
    static func panelTab(_ name: String) -> String { "reader.panel.tab.\(name)" }
    static let panelTabs = "reader.panel.tabs"
    static let panelClose = "reader.panel.close"
    static func tocEntry(_ title: String) -> String { "reader.toc.entry.\(title)" }
    static func tocToggle(_ title: String) -> String { "reader.toc.toggle.\(title)" }
    static let inBookField = "reader.inbook.field"
    static func inBookHit(_ i: Int) -> String { "reader.inbook.hit.\(i)" }
    static let stickyCard = "reader.sticky.card"
    static let stickyText = "reader.sticky.text"
    static let stickyKeyboard = "sticky.keyboard"
    static let stickyClose = "reader.sticky.close"
    static let stickyInk = "reader.sticky.ink"
    static func stickyIcon(_ id: String) -> String { "reader.sticky.\(id)" }
    static let highlightMenu = "reader.highlight.menu"
    static let notesPanel = "notes.panel"
    static let notesNewSheet = "notes.newSheet"
    static let notesRefChip = "notes.refChip"
    static let notesSendMenu = "notes.sendMenu"
    static let notesSend = "notes.send"
    static let notesSendOne = "notes.sendOne"
    static let notesCaption = "notes.caption"
    /// The sheet's «···» menu (paper, send this sheet, delete; in the compact panel also the send caption).
    static let notesMenu = "notes.menu"
    static let notesCanvas = "notes.canvas"
    static let notesModePanel = "notes.mode.panel"
    static let notesModeCalco = "notes.mode.calco"
    static func sheetTool(_ name: String) -> String { "notes.tool.\(name)" }
    static let calcoChip = "notes.calco.chip"
    static let calcoHide = "notes.calco.hide"
    static let calcoPanel = "notes.calco.panel"
    static let lassoBar = "notes.lasso.bar"
    static let tagFilter = "library.tags.filter"
    static let tagShowAll = "library.tags.all"
    static func tocThumbnail(_ page: Int) -> String { "toc.thumb.\(page)" }
    static let lassoColor = "notes.lasso.color"
    static let lassoCopy = "notes.lasso.copy"
    static let lassoDuplicate = "notes.lasso.duplicate"
    static let lassoDelete = "notes.lasso.delete"
    static let gotoField = "reader.goto.field"
    static let libretaMissing = "libreta.missing"
    static let root = "root"
    // Settings
    static let settings = "settings"
    static let settingsDone = "settings.done"
    static func settingsSection(_ name: String) -> String { "settings.section.\(name)" }
    static let settingsContinuous = "settings.continuous"
    static let settingsTurnSlide = "settings.turn.slide"
    static let settingsTurnCurl = "settings.turn.curl"
    static let settingsTwoPages = "settings.twoPages"
    static let settingsDarkPages = "settings.darkPages"
    static let settingsNotesMode = "settings.notesMode"
    static let settingsExportAll = "settings.exportAll"
    static let settingsImport = "settings.import"
    static let settingsCheck = "settings.check"
}
