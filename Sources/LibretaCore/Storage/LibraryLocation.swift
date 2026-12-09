import Foundation

/// Location of a Libreta library on disk.
///
/// Layout: `<root>/libreta.sqlite` (+ `-wal`/`-shm`), `<root>/assets/<aa>/<sha256>` (aa = first two hex digits) and
/// `<root>/tmp/` (scratch space of imports).
public struct LibraryLocation: Hashable, Sendable {
    /// Library directory.
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// `$LIBRETA_HOME` if set (non-empty), else `~/Library/Application Support/Libreta/` (macOS / iPadOS sandbox
    /// container). Tests always set `LIBRETA_HOME` to a temporary directory.
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> LibraryLocation {
        if let home = environment["LIBRETA_HOME"], !home.isEmpty {
            let expanded = (home as NSString).expandingTildeInPath
            return LibraryLocation(root: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return LibraryLocation(root: base.appendingPathComponent("Libreta", isDirectory: true))
    }

    /// Library from an explicit `--home` override, else the environment.
    public static func resolve(home: String?) -> LibraryLocation {
        if let home, !home.isEmpty {
            return LibraryLocation(root: URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true))
        }
        return resolve()
    }

    public var databaseURL: URL { root.appendingPathComponent("libreta.sqlite") }
    public var assetsURL: URL { root.appendingPathComponent("assets", isDirectory: true) }

    /// `assets/<aa>/<sha256>`.
    public func assetURL(_ id: String) -> URL {
        assetsURL.appendingPathComponent(String(id.prefix(2)), isDirectory: true).appendingPathComponent(id)
    }

    /// Scratch space for imports (`<root>/tmp`, same volume as the assets so files can be moved into place).
    /// Leftovers of a crash are removed by `collectGarbage`.
    public var temporaryURL: URL { root.appendingPathComponent("tmp", isDirectory: true) }

    /// A new empty directory under `temporaryURL`.
    func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = temporaryURL.appendingPathComponent("\(prefix)-\(IDGenerator.make())", isDirectory: true)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch {
            throw LibretaError(.io, "No se puede crear un directorio temporal en la biblioteca: \(error.localizedDescription)")
        }
        return url
    }

    public var path: String { root.path }

    /// Creates the library directories if needed.
    public func ensureExists() throws {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        } catch {
            throw LibretaError(.io, "No se puede crear la biblioteca en \(root.path): \(error.localizedDescription)")
        }
    }
}
