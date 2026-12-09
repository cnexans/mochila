import SwiftUI

/// Styles that exist only on macOS (the iPad keeps SwiftUI's defaults).
extension View {
    @ViewBuilder
    func checkboxStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        self
        #endif
    }

    @ViewBuilder
    func borderlessMenuStyle() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton)
        #else
        self
        #endif
    }
}
