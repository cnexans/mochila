import LienzoCore
import SwiftUI

/// Floating palette over the window: ⌘F search, ⌘K quick palette, ⌘O go to board.
/// ↑ ↓ move, ↩ opens, ⎋ or a click outside closes.
struct CommandPaletteView: View {
    @Environment(AppModel.self) private var app
    @FocusState private var fieldFocused: Bool

    static let width: CGFloat = 580

    var body: some View {
        if let state = app.palette {
            ZStack(alignment: .top) {
                Color.black.opacity(0.08)
                    .contentShape(Rectangle())
                    .onTapGesture { app.closePalette() }
                    .accessibilityHidden(true)
                panel(state)
                    .padding(.top, 56)
            }
            .transition(.opacity)
        }
    }

    private func panel(_ state: PaletteState) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: state.mode.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                TextField(state.mode.placeholder, text: Binding(get: { app.palette?.query ?? "" },
                                                                set: { app.updatePaletteQuery($0) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($fieldFocused)
                    .onSubmit { app.activatePaletteEntry() }
                    .onKeyPress(.upArrow) {
                        app.movePaletteSelection(by: -1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        app.movePaletteSelection(by: 1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        app.closePalette()
                        return .handled
                    }
                    #if os(macOS)
                    .onExitCommand { app.closePalette() }
                    #endif
                    .accessibilityIdentifier(AccessibilityID.paletteField)
                if state.mode == .search {
                    Picker("Alcance", selection: Binding(get: { app.palette?.scope ?? .library }, set: { app.setPaletteScope($0) })) {
                        ForEach(PaletteScope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(app.navigation.currentBoardId == nil)
                    .accessibilityIdentifier(AccessibilityID.paletteScope)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !state.results.isEmpty || !state.query.isEmpty {
                Divider()
                results(state)
            }
            footer(state)
        }
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.palette)
    }

    @ViewBuilder
    private func results(_ state: PaletteState) -> some View {
        if state.results.isEmpty {
            Text(state.mode == .search ? "Sin resultados para «\(state.query)»" : "No hay coincidencias")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(state.results.enumerated()), id: \.element.id) { index, entry in
                            PaletteRow(entry: entry, isSelected: index == state.selectedIndex)
                                .id(index)
                                .onTapGesture { app.activatePaletteEntry(at: index) }
                                .onHover { if $0 { app.selectPaletteEntry(at: index) } }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier(AccessibilityID.paletteResult(index))
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: state.selectedIndex) { _, index in
                    proxy.scrollTo(index)
                }
            }
        }
    }

    private func footer(_ state: PaletteState) -> some View {
        HStack(spacing: 14) {
            Label("navegar", systemImage: "arrow.up.arrow.down")
            Label("abrir", systemImage: "return")
            Label("cerrar", systemImage: "escape")
            Spacer()
            if state.mode == .search, !state.results.isEmpty {
                Text(state.results.count >= AppModel.paletteSearchLimit ? "\(state.results.count)+ resultados" : "\(state.results.count) resultados")
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03))
    }
}

private struct PaletteRow: View {
    let entry: PaletteEntry
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.symbol)
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.white : Theme.selection)
                .frame(width: 20)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let snippet = entry.snippet, !snippet.isEmpty {
                    Text(SnippetFormatter.attributed(snippet))
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.primary.opacity(0.8))
                        .lineLimit(2)
                }
                if let subtitle = entry.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isSelected ? Theme.selection : Color.clear))
        .contentShape(Rectangle())
    }
}
