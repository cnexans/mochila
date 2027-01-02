// Keep exhaustive. A new model kind requires an explicit, stable wire identifier.
extension ElementKind {
    public var syncTypeID: String {
        switch self {
        case .stroke: return "libreta.stroke.v1"
        case .text: return "libreta.text.v1"
        case .image: return "libreta.image.v1"
        }
    }

    public static func fromSyncTypeID(_ id: String) -> Self? {
        allCases.first { $0.syncTypeID == id }
    }
}

/// Structural records of a synced Libreta document (docs/2026/12-15-sincronizacion-local/WIRE.md «Libreta documents»).
/// Keep exhaustive: `conformance/sync-structural-types.txt` lists the same IDs.
public enum SyncStructure: String, CaseIterable, Sendable {
    case folder, notebook, page, pdf

    public var syncTypeID: String {
        switch self {
        case .folder: return "libreta.folder.v1"
        case .notebook: return "libreta.notebook.v1"
        case .page: return "libreta.page.v1"
        case .pdf: return "libreta.pdf.v1"
        }
    }

    /// Notebooks (default paper) and pages whose paper is a second-generation template: versions that cannot draw it
    /// refuse the document and ask for an update.
    public static let newPaperNotebookSyncTypeID = "libreta.notebook.v2"
    public static let newPaperPageSyncTypeID = "libreta.page.v2"

    public static var allSyncTypeIDs: [String] { allCases.map(\.syncTypeID) + [newPaperNotebookSyncTypeID, newPaperPageSyncTypeID] }

    /// The type of this record when it carries `paper`.
    public func syncTypeID(paper: PaperTemplate) -> String {
        guard paper.isSecondGeneration else { return syncTypeID }
        switch self {
        case .notebook: return Self.newPaperNotebookSyncTypeID
        case .page: return Self.newPaperPageSyncTypeID
        case .folder, .pdf: return syncTypeID
        }
    }

    public static func fromSyncTypeID(_ id: String) -> Self? {
        switch id {
        case newPaperNotebookSyncTypeID: return .notebook
        case newPaperPageSyncTypeID: return .page
        default: return allCases.first { $0.syncTypeID == id }
        }
    }
}
