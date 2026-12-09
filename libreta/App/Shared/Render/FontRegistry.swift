import CoreText
import Foundation
import LibretaCore

/// Registers the bundled OFL fonts (Source Serif 4, JetBrains Mono, Caveat — `shared/fonts/`, copied into the app as
/// the `fonts` resource folder) for this process, and installs the CoreText text drawer the core renderer uses.
enum FontRegistry {
    private static var done = false
    private static let lock = NSLock()

    /// Idempotent. Logic tests (no app bundle) fall back to the source tree's `shared/fonts`.
    static func registerBundledFonts() {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        for url in fontURLs() {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        CoreTextBoxDrawer.fontLock.lock()
        CoreTextBoxDrawer.fontCache.removeAll()
        CoreTextBoxDrawer.fontLock.unlock()
        TextBoxDrawers.standard = CoreTextBoxDrawer()
    }

    static func fontURLs() -> [URL] {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("fonts", isDirectory: true)) }
        // App/Shared/Render/FontRegistry.swift → repository root.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        dirs.append(root.appendingPathComponent("shared/fonts", isDirectory: true))
        let fm = FileManager.default
        for dir in dirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let fonts = names.filter { $0.hasSuffix(".ttf") || $0.hasSuffix(".otf") }.sorted()
            if !fonts.isEmpty { return fonts.map { dir.appendingPathComponent($0) } }
        }
        return []
    }
}
