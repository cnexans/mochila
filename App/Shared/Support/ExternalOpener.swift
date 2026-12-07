import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Every URL or file the app hands to other apps goes through here.
///
/// - Only web (`http`, `https`), `mailto` and `file` URLs are opened: notes and link cards may be
///   written by agents, and arbitrary schemes would launch arbitrary apps.
/// - With `LIENZO_NO_OPEN=1` (UI tests, like the CLI's `open`) nothing is launched; the last
///   request is remembered in `lastRequest` so tests can assert it.
@MainActor
enum ExternalOpener {
    static let allowedSchemes: Set<String> = ["http", "https", "mailto", "file"]

    /// True when the environment disables launching other apps.
    static let isDisabled: Bool = {
        let value = ProcessInfo.processInfo.environment["LIENZO_NO_OPEN"]?.lowercased()
        return value == "1" || value == "true" || value == "yes"
    }()

    /// Last URL that would have been opened (set even when opening is disabled).
    private(set) static var lastRequest: URL?

    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme)
    }

    /// Opens an allowed URL in its default app. Returns false when the URL was refused.
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard isAllowed(url) else { return false }
        lastRequest = url
        guard !isDisabled else { return true }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
        return true
    }

    #if os(macOS)
    /// Opens a local file with a specific app (bundle id), falling back to the default app.
    static func open(file url: URL, preferringApp bundleId: String) {
        lastRequest = url
        guard !isDisabled else { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Reveals a file in Finder.
    static func reveal(_ url: URL) {
        lastRequest = url
        guard !isDisabled else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    #endif
}
