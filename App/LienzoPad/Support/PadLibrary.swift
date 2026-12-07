import Foundation
import LienzoCore

/// Where the iPad app and its Share Extension keep the library.
///
/// - `LIENZO_HOME` (environment, or the `-LIENZO_HOME <dir>` launch argument) wins: tests always
///   pass a fresh temporary directory.
/// - Otherwise `Library/Application Support/Lienzo` inside the app group container
///   (`group.dev.lienzo`), so the "Guardar en Lienzo" extension writes into the same library.
/// - Without the app group (unsigned builds) the app's own Application Support is used.
///
/// The app records the library it opened in the app group defaults (`libraryPath`); the extension
/// uses that path, so it always saves into the library the app shows (including a test library).
enum PadLibrary {
    static let appGroup = "group.dev.lienzo"
    static let libraryPathKey = "libraryPath"
    /// The board the extension saved to last.
    static let lastShareBoardKey = "lastShareBoard"
    /// The board open in the app (written by the app on every navigation).
    static let lastBoardKey = "lastBoard"

    /// Defaults shared by the app and the extension (standard defaults without the app group).
    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    /// App group container, when the app group entitlement is present.
    static var groupContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    /// `Library/Application Support/Lienzo` in the app group container, else in the app's own
    /// container.
    static var defaultRoot: URL {
        if let group = groupContainer {
            return group.appendingPathComponent("Library/Application Support/Lienzo", isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("Lienzo", isDirectory: true)
    }

    /// Library for the app: `LIENZO_HOME` (environment or launch argument), else `defaultRoot`.
    static func appLocation(environment: [String: String] = ProcessInfo.processInfo.environment,
                            defaults: UserDefaults = .standard) -> LibraryLocation {
        if let home = environment["LIENZO_HOME"], !home.isEmpty {
            return LibraryLocation.resolve(home: home)
        }
        if let argument = defaults.string(forKey: "LIENZO_HOME"), !argument.isEmpty {
            return LibraryLocation.resolve(home: argument)
        }
        return LibraryLocation(root: defaultRoot)
    }

    /// Library for the Share Extension: the one the app opened last, else `defaultRoot`.
    static func extensionLocation(defaults: UserDefaults = sharedDefaults) -> LibraryLocation {
        if let path = defaults.string(forKey: libraryPathKey), !path.isEmpty {
            return LibraryLocation(root: URL(fileURLWithPath: path, isDirectory: true))
        }
        return LibraryLocation(root: defaultRoot)
    }

    /// Called by the app after opening `location`.
    static func recordOpenedLibrary(_ location: LibraryLocation, defaults: UserDefaults = sharedDefaults) {
        defaults.set(location.root.path, forKey: libraryPathKey)
    }

    /// Called by the app whenever it opens a board (`AppModel.onRememberCurrentBoard`).
    static func recordOpenBoard(_ boardId: String, defaults: UserDefaults = sharedDefaults) {
        defaults.set(boardId, forKey: lastBoardKey)
    }

    /// Board the extension preselects: the one it saved to last, else the board open in the app,
    /// else the first board (tree order). Ids that are not in `boardIds` (deleted boards, another
    /// library) are skipped.
    static func preferredShareBoard(among boardIds: [String], defaults: UserDefaults = sharedDefaults) -> String? {
        let candidates = [defaults.string(forKey: lastShareBoardKey), defaults.string(forKey: lastBoardKey)].compactMap { $0 }
        return candidates.first { boardIds.contains($0) } ?? boardIds.first
    }
}
