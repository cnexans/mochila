import AppKit

/// Development aid (Debug builds only), the Lienzo twin of Libreta's: `LIENZO_DEBUG_SNAPSHOT=<file.png>` writes a
/// picture of the main window after `LIENZO_DEBUG_SNAPSHOT_DELAY` seconds (default 4), rendered by the app itself (no
/// screen recording permission needed). Used to review the sync screens (`MOCHILA_SYNC_FAKE=<scenario>`) without
/// driving the GUI.
enum DebugSnapshot {
    static func scheduleIfRequested() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        guard let path = env["LIENZO_DEBUG_SNAPSHOT"], !path.isEmpty else { return }
        let delay = Double(env["LIENZO_DEBUG_SNAPSHOT_DELAY"] ?? "") ?? 4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                  let view = window.contentView?.superview ?? window.contentView else { return }
            let rect = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        #endif
    }
}
