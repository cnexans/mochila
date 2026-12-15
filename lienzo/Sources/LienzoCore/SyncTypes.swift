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

    public static func fromSyncTypeID(_ id: String) -> Self? {
        allCases.first { $0.syncTypeID == id }
    }
}
