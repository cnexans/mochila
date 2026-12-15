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
