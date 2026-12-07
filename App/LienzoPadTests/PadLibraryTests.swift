import LienzoCore
import XCTest

/// Where the iPad app and the Share Extension open the library (docs/MOBILE_NOTES.md).
final class PadLibraryTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "lienzo-pad-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testLienzoHomeEnvironmentWins() {
        defaults.set("/private/tmp/argument", forKey: "LIENZO_HOME")
        let location = PadLibrary.appLocation(environment: ["LIENZO_HOME": "/private/tmp/lienzo-env"], defaults: defaults)
        XCTAssertEqual(location.root.path, "/private/tmp/lienzo-env")
    }

    func testLienzoHomeLaunchArgumentIsUsedWithoutEnvironment() {
        // `-LIENZO_HOME <dir>` on the launch arguments lands in the argument domain of the defaults.
        defaults.set("/private/tmp/lienzo-arg", forKey: "LIENZO_HOME")
        let location = PadLibrary.appLocation(environment: [:], defaults: defaults)
        XCTAssertEqual(location.root.path, "/private/tmp/lienzo-arg")
    }

    func testDefaultLibraryIsApplicationSupportLienzo() {
        let location = PadLibrary.appLocation(environment: [:], defaults: defaults)
        XCTAssertEqual(location.root, PadLibrary.defaultRoot)
        XCTAssertTrue(location.root.path.hasSuffix("Library/Application Support/Lienzo"), location.root.path)
    }

    func testExtensionOpensTheLibraryTheAppRecorded() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-pad-ext-\(UUID().uuidString)")
        PadLibrary.recordOpenedLibrary(LibraryLocation(root: home), defaults: defaults)
        XCTAssertEqual(PadLibrary.extensionLocation(defaults: defaults).root.standardizedFileURL.path, home.standardizedFileURL.path)
        defaults.removeObject(forKey: PadLibrary.libraryPathKey)
        XCTAssertEqual(PadLibrary.extensionLocation(defaults: defaults).root, PadLibrary.defaultRoot)
    }

    func testShareExtensionPreselectsLastShareBoardThenTheBoardOpenInTheApp() {
        let boards = ["root1", "child", "root2"]
        XCTAssertEqual(PadLibrary.preferredShareBoard(among: boards, defaults: defaults), "root1", "first board by default")
        PadLibrary.recordOpenBoard("child", defaults: defaults)
        XCTAssertEqual(PadLibrary.preferredShareBoard(among: boards, defaults: defaults), "child", "the board open in the app")
        defaults.set("root2", forKey: PadLibrary.lastShareBoardKey)
        XCTAssertEqual(PadLibrary.preferredShareBoard(among: boards, defaults: defaults), "root2", "the board shared to last")
        XCTAssertEqual(PadLibrary.preferredShareBoard(among: ["root1", "child"], defaults: defaults), "child",
                       "a deleted last-share board falls back to the open board")
        XCTAssertNil(PadLibrary.preferredShareBoard(among: [], defaults: defaults))
    }

    /// The app writes the board it opens to the group defaults (`PadBootstrap` installs the hook), so
    /// the extension's fallback is the board the user has open.
    @MainActor
    func testOpeningABoardRecordsItForTheShareExtension() throws {
        let h = try PadHarness()
        defer { h.tearDown() }
        let defaults = defaults!
        h.app.onRememberCurrentBoard = { PadLibrary.recordOpenBoard($0, defaults: defaults) }
        let first = try h.makeBoard("Primero")
        let second = try h.makeBoard("Segundo", open: false)
        XCTAssertEqual(defaults.string(forKey: PadLibrary.lastBoardKey), first.id)
        h.app.navigate(to: second.id)
        XCTAssertEqual(defaults.string(forKey: PadLibrary.lastBoardKey), second.id)
        XCTAssertEqual(PadLibrary.preferredShareBoard(among: [first.id, second.id], defaults: defaults), second.id)
    }

    @MainActor
    func testExportFileNamesUseTheBoardTitle() {
        XCTAssertEqual(AppModel.exportFileName(title: "Plan Q1", format: .lienzo), "Plan Q1.lienzo")
        XCTAssertFalse(AppModel.exportFileName(title: "A/B", format: .md).contains("/"))
    }

    /// File names have at most 255 bytes: long titles are cut on a character boundary (accents and
    /// emoji whole, counted decomposed as HFS+ stores them) and end in "…".
    @MainActor
    func testExportFileNamesOfLongTitlesFitTheFileSystem() {
        let accented = String(repeating: "Investigación ", count: 20)
        let name = AppModel.exportFileName(title: accented, format: .lienzo)
        XCTAssertTrue(name.hasSuffix("….lienzo"), name)
        XCTAssertLessThanOrEqual(name.decomposedStringWithCanonicalMapping.utf8.count, 255)
        let base = String(name.dropLast(".lienzo".count + 1))
        XCTAssertTrue(accented.hasPrefix(base.trimmingCharacters(in: .whitespaces)))
        XCTAssertFalse(base.hasSuffix(" "))

        let emoji = String(repeating: "👩‍👩‍👧‍👦", count: 30)
        let emojiBase = AppModel.truncatedFileBaseName(emoji, maxBytes: AppModel.exportBaseNameMaxBytes)
        XCTAssertTrue(emojiBase.hasSuffix("…"))
        XCTAssertLessThanOrEqual(emojiBase.utf8.count, AppModel.exportBaseNameMaxBytes)
        XCTAssertTrue(emojiBase.dropLast().allSatisfy { $0 == "👩‍👩‍👧‍👦" }, "a grapheme was split")

        let short = "Plan Q1 — investigación"
        XCTAssertEqual(AppModel.truncatedFileBaseName(short, maxBytes: AppModel.exportBaseNameMaxBytes), short)
    }
}
