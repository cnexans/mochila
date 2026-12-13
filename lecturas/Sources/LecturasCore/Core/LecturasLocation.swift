import Foundation
import LibretaCore

/// Where a Lecturas library lives (docs/SPEC.md «Architecture» Library location, D44).
///
/// Layout: `lecturas.db` (+ `-wal`/`-shm`), `books/` (the library's own copies), `covers/<bookId>.jpg`, `notes/` (a
/// LibretaCore library holding one notebook per book with sheets) and `tmp/` (in-progress copies and exports,
/// `tmp/outbox/` for packages handed to Libreta).
public struct LecturasLocation: Hashable, Sendable {
    public let root: URL

    public init(root: URL) { self.root = root.standardizedFileURL }

    public var databaseURL: URL { root.appendingPathComponent("lecturas.db") }
    public var booksURL: URL { root.appendingPathComponent("books", isDirectory: true) }
    public var coversURL: URL { root.appendingPathComponent("covers", isDirectory: true) }
    public var notesURL: URL { root.appendingPathComponent("notes", isDirectory: true) }
    public var tmpURL: URL { root.appendingPathComponent("tmp", isDirectory: true) }
    public var outboxURL: URL { tmpURL.appendingPathComponent("outbox", isDirectory: true) }
    public var path: String { root.path }

    public func bookURL(fileName: String) -> URL { booksURL.appendingPathComponent(fileName, isDirectory: false) }
    /// The book file's path with its name in NFC bytes, for creating and renaming it: `URL` decomposes names (NFD),
    /// and a name must be written exactly as `files.file_name` holds it so a byte-exact file system (ext4, a backup)
    /// finds it (Implementation decisions «NFC file names»). Lookups through `bookURL` are fine on APFS.
    public func bookPath(fileName: String) -> String { booksURL.path + "/" + fileName.precomposedStringWithCanonicalMapping }
    public func coverURL(bookId: String) -> URL { coversURL.appendingPathComponent("\(bookId).jpg", isDirectory: false) }

    /// The app's library: `$LECTURAS_HOME` when set (tests always set it), else `~/Library/Application Support/Lecturas`
    /// (inside the app's container when sandboxed).
    public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment) -> LecturasLocation {
        if let home = environment["LECTURAS_HOME"], !home.isEmpty {
            return LecturasLocation(root: URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true))
        }
        return LecturasLocation(root: applicationSupport.appendingPathComponent("Lecturas", isDirectory: true))
    }

    /// The CLI's library (D44): `--home`, else `$LECTURAS_HOME`, else the sandboxed Mac app's container
    /// (`~/Library/Containers/dev.lecturas.Lecturas/Data/Library/Application Support/Lecturas`) when it exists, else
    /// `~/Library/Application Support/Lecturas` (the Debug app's).
    public static func resolveForCLI(home: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> LecturasLocation {
        if let home, !home.isEmpty {
            return LecturasLocation(root: URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true))
        }
        if let env = environment["LECTURAS_HOME"], !env.isEmpty {
            return LecturasLocation(root: URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true))
        }
        let container = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Containers/dev.lecturas.Lecturas/Data/Library/Application Support/Lecturas",
                                    isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: container.path, isDirectory: &isDir), isDir.boolValue {
            return LecturasLocation(root: container)
        }
        return LecturasLocation(root: applicationSupport.appendingPathComponent("Lecturas", isDirectory: true))
    }

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    }

    /// Creates the library's directories when missing.
    public func ensureExists() throws {
        for url in [root, booksURL, coversURL, notesURL, tmpURL] {
            do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch {
                throw LibretaError(.io, "No se puede crear la biblioteca en \(root.path): \(SystemErrorText.spanish(error))")
            }
        }
    }

    /// A new empty directory under `tmp/`.
    func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = tmpURL.appendingPathComponent("\(prefix)-\(IDGenerator.make())", isDirectory: true)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch {
            throw LibretaError(.io, "No se puede crear un directorio temporal en la biblioteca: \(SystemErrorText.spanish(error))")
        }
        return url
    }
}
