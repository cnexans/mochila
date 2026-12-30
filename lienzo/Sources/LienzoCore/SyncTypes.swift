// Keep exhaustive. A new model kind requires an explicit, stable wire identifier.
extension ItemKind {
    public var syncTypeID: String {
        switch self {
        case .note: return "lienzo.note.v1"
        case .link: return "lienzo.link.v1"
        case .video: return "lienzo.video.v1"
        case .image: return "lienzo.image.v1"
        case .board: return "lienzo.board.v1"
        case .ref: return "lienzo.ref.v1"
        case .column: return "lienzo.column.v1"
        }
    }

    /// Notes with a look (sticky, shapes…): versions that cannot draw them refuse the document («Actualización
    /// necesaria») instead of receiving it as plain notes and sending it back without its look.
    public static let elementSyncTypeID = "lienzo.note.v2"

    /// Text elements with their own size (`content.fontSize`): versions that cannot draw the size refuse the document
    /// instead of sending it back at the default size.
    public static let scaledTextSyncTypeID = "lienzo.note.v3"

    /// Every card type this version understands, unordered.
    public static var allSyncTypeIDs: [String] { allCases.map(\.syncTypeID) + [elementSyncTypeID, scaledTextSyncTypeID] }

    public static func fromSyncTypeID(_ id: String) -> Self? {
        id == elementSyncTypeID || id == scaledTextSyncTypeID ? .note : allCases.first { $0.syncTypeID == id }
    }
}

extension Item {
    public var syncTypeID: String {
        guard kind == .note, content.look != nil else { return kind.syncTypeID }
        return content.fontSize != nil ? ItemKind.scaledTextSyncTypeID : ItemKind.elementSyncTypeID
    }
}

/// Structural sync records that are not cards (WIRE.md «Manifest and records»): the board row of a board document and
/// its connections. `lienzo.board.v1` is the child-board CARD, distinct from the root. Keep exhaustive.
public enum SyncStructuralType: String, CaseIterable, Sendable {
    case root
    case connection

    public var syncTypeID: String {
        switch self {
        case .root: return "lienzo.root.v1"
        case .connection: return "lienzo.connection.v1"
        }
    }

    public static func fromSyncTypeID(_ id: String) -> Self? {
        allCases.first { $0.syncTypeID == id }
    }
}
