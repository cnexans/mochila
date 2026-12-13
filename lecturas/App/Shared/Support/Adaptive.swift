import SwiftUI

/// Width-driven layout helpers (docs/APP_NOTES.md «Adaptive layout»). Every screen picks its layout from the width it
/// actually gets, not from the device or the orientation: an iPad in portrait (820 pt), a half-screen window (≈ 590 pt)
/// or a narrow window (≈ 320–410 pt) all get a layout that fits, and the Mac's window can be made as small.
enum Adaptive {
    /// The import batch shows the file list beside the ficha walk from this width; below it the list is a
    /// collapsible strip above the walk.
    static let importSideBySide: CGFloat = 900
    /// The ficha keeps its cover column beside the fields from this width; below it the cover goes on top.
    static let fichaTwoColumns: CGFloat = 640
    /// Ajustes keeps its section list beside the section from this width; below it the sections become a menu row.
    static let settingsSidebar: CGFloat = 620
    /// The library header shows the brand, the Focus / Cuadrícula control and «Cargar» with its title from this width.
    static let headerFull: CGFloat = 760
    /// The chip row keeps «Etiquetas» and the sort menu on the same line as the chips from this width.
    static let chipsOneRow: CGFloat = 700

    /// Smallest comfortable hit target on touch screens (Apple HIG).
    #if os(iOS)
    static let minHit: CGFloat = 44
    #else
    static let minHit: CGFloat = 28
    #endif

    /// A forced narrow window for UI tests (`LECTURAS_UI_TEST_WIDTH`, points): the root view is laid out at that width
    /// with a compact size class, which is what a narrow Split View / Slide Over window gives. 0 = off.
    static let testWidth: CGFloat = {
        guard let s = ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_WIDTH"], let w = Double(s), w > 0 else { return 0 }
        return CGFloat(w)
    }()
}

extension View {
    /// A sheet's size. Mac: the given size (a sheet takes its content's size). iPad: the system sizes the sheet (page
    /// sized, clamped to the window; full screen in a compact window) and the content fills it, so nothing lays out
    /// wider than the window (review round 2: a fixed 980 pt sheet overflowed an 820 pt portrait window).
    @ViewBuilder func adaptiveSheet(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        self.frame(width: width, height: height)
        #else
        if #available(iOS 18.0, *) {
            self.frame(idealWidth: width, maxWidth: .infinity, idealHeight: height, maxHeight: .infinity)
                .presentationSizing(.page)
        } else {
            self.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #endif
    }

    /// Lays the root out at `Adaptive.testWidth` with a compact size class (UI tests of narrow windows); no-op otherwise.
    /// Sheets apply it to their content too: in a real Split View / Slide Over window a sheet is as narrow as the window,
    /// but the simulated one presents them from the full-screen scene.
    @ViewBuilder func narrowWindowForTests() -> some View {
        if Adaptive.testWidth > 0 {
            #if os(iOS)
            self.frame(width: Adaptive.testWidth)
                .environment(\.horizontalSizeClass, .compact)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.85).ignoresSafeArea())
            #else
            self.frame(width: Adaptive.testWidth)
            #endif
        } else {
            self
        }
    }
}

/// Measures the width the parent offers (a zero-height reader, so it never changes the layout) and passes it down.
struct WidthReader<Content: View>: View {
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var width: CGFloat = 0

    var body: some View {
        content(width)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { width = g.size.width }
                    .onChange(of: g.size.width) { _, w in width = w }
            })
    }
}
