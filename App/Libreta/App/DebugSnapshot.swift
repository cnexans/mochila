import AppKit

/// Development aid (UI testing builds of the environment only): `LIBRETA_DEBUG_SNAPSHOT=<file.png>` writes a picture
/// of the main window after `LIBRETA_DEBUG_SNAPSHOT_DELAY` seconds (default 4), rendered by the app itself (no screen
/// recording permission needed). Used to review layouts without driving the GUI.
enum DebugSnapshot {
    static func scheduleIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["LIBRETA_UI_TESTING"] == "1", let path = env["LIBRETA_DEBUG_SNAPSHOT"], !path.isEmpty else { return }
        let delay = Double(env["LIBRETA_DEBUG_SNAPSHOT_DELAY"] ?? "") ?? 4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                  let view = window.contentView?.superview ?? window.contentView else { return }
            let rect = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: rep)
            // Layer contents set directly (page images, ink) are not drawn by cacheDisplay: composite the layer tree.
            if let layer = view.layer, let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
                ctx.saveGState()
                if env["LIBRETA_DEBUG_SNAPSHOT_FLIP"] == "1" {
                    ctx.translateBy(x: 0, y: rect.height)
                    ctx.scaleBy(x: 1, y: -1)
                }
                layer.render(in: ctx)
                ctx.restoreGState()
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
