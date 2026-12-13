import LecturasCore
import SwiftUI

/// The window's content on Mac and iPad: the library, or the reader over it; app-wide alerts, the missing-Libreta
/// dialog (docs/SPEC.md «Libreta integration») and Ajustes (D17).
struct RootView: View {
    @ObservedObject var app: AppModel
    @Binding var focusSearchRequest: Int

    var body: some View {
        ZStack {
            LibraryScreen(model: app.libraryModel, focusSearchRequest: $focusSearchRequest)
                .opacity(app.libraryShown ? 1 : 0)
                .allowsHitTesting(app.libraryShown)
                .accessibilityHidden(!app.libraryShown)
            if let reader = app.reader {
                ReaderScreen(reader: reader)
                    .id(reader.bookId)
                    .allowsHitTesting(!app.readerClosing)
                    .transition(.opacity)
            } else if let opening = app.opening {
                ReaderOpeningView(app: app, opening: opening)
                    .transition(.opacity)
            }
        }
        .narrowWindowForTests()
        .environmentObject(app)
        .tint(Theme.accent)
        .font(AppFont.ui(13))
        .foregroundStyle(Theme.text)
        .sheet(isPresented: $app.showSettings) {
            SettingsView(app: app).environmentObject(app)
        }
        .alert(app.alert?.title ?? "", isPresented: Binding(get: { app.alert != nil }, set: { if !$0 { app.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.alert?.message ?? "")
        }
        .confirmationDialog("Para enviar a Libreta necesitás tener Libreta instalada.",
                            isPresented: Binding(get: { app.libretaMissing != nil }, set: { if !$0 { app.libretaMissing = nil } }),
                            titleVisibility: .visible, presenting: app.libretaMissing) { missing in
            if missing.package != nil {
                Button("Guardar paquete .libreta…") {
                    Task { await LibretaActions.savePackage(app: app, missing: missing) }
                }
            }
            if let pdf = missing.notesPDF {
                Button("Exportar PDF…") {
                    Task {
                        do { _ = try await pdf() } catch {
                            app.alert = .init(title: "No se pudo exportar", message: UserFacing.message(error))
                        }
                    }
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Libreta es la app de cuadernos de Mochila. También podés guardar el paquete y abrirlo en Libreta más tarde.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.root)
        #if os(macOS)
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }
}

/// The reader's frame while an EPUB is prepared off the main thread: the top bar with «Biblioteca» and the title, the
/// page area with a spinner.
struct ReaderOpeningView: View {
    @ObservedObject var app: AppModel
    let opening: AppModel.OpeningBook

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { app.cancelOpening() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        Text("Biblioteca").font(AppFont.ui(14, .medium))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Volver a la biblioteca")
                Spacer(minLength: 12)
                Text(opening.title).font(AppFont.ui(14, .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: 520)
                Spacer(minLength: 12)
                Color.clear.frame(width: 110, height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.leading, Theme.titlebarLeading)
            .frame(height: 56)
            .background(Theme.bar)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            VStack(spacing: 10) {
                ProgressView().controlSize(.regular)
                Text("Abriendo el libro…").font(AppFont.ui(13)).foregroundStyle(Theme.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.ground)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.readerOpening)
    }
}
