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

    public static func fromSyncTypeID(_ id: String) -> Self? {
        allCases.first { $0.syncTypeID == id }
    }
}
