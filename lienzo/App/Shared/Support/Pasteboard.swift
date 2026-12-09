
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Small wrapper over the general pasteboard.
@MainActor
enum Pasteboard {
    static func copy(_ string: String) {
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }

    /// Plain text on the general pasteboard, if any.
    static func string() -> String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.hasStrings ? UIPasteboard.general.string : UIPasteboard.general.url?.absoluteString
        #endif
    }
}
