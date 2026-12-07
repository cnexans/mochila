import Foundation

/// Location of a Lienzo library on disk.
///
/// Layout: `<root>/lienzo.sqlite` (+ `-wal`/`-shm`) and `<root>/assets/<sha256>`.
public struct LibraryLocation: Hashable, Sendable {
    /// Library directory.
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// `$LIENZO_HOME` if set (non-empty), else `~/Library/Application Support/Lienzo/`.
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> LibraryLocation {
        if let home = environment["LIENZO_HOME"], !home.isEmpty {
            let expanded = (home as NSString).expandingTildeInPath
            return LibraryLocation(root: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return LibraryLocation(root: base.appendingPathComponent("Lienzo", isDirectory: true))
    }

    /// Library from an explicit `--home` override or the environment.
    public static func resolve(home: String?) -> LibraryLocation {
        if let home, !home.isEmpty {
            return LibraryLocation(root: URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true))
        }
        return resolve()
    }

    public var databaseURL: URL { root.appendingPathComponent("lienzo.sqlite") }
    public var assetsURL: URL { root.appendingPathComponent("assets", isDirectory: true) }
    public func assetURL(_ id: String) -> URL { assetsURL.appendingPathComponent(id) }

    /// Path string used as the `object` of the `dev.lienzo.changed` notification.
    public var path: String { root.path }

    /// Creates the library directories if needed.
    public func ensureExists() throws {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        } catch {
            throw LienzoError(.io, "cannot create library at \(root.path): \(error.localizedDescription)")
        }
    }
}
