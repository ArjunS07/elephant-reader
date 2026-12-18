import SwiftUI

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        let palette = library.palette
        Group {
            if library.signedIn {
                TabView(selection: $router.tab) {
                    Tab("Feed", systemImage: "newspaper", value: AppTab.feed) {
                        NavigationStack(path: $router.feedPath) {
                            FeedView().readerDestination().paletteBars(palette)
                        }
                    }
                    Tab("Later", systemImage: "bookmark", value: AppTab.later) {
                        NavigationStack(path: $router.laterPath) {
                            LaterView().readerDestination().paletteBars(palette)
                        }
                    }
                    Tab("Read", systemImage: "checkmark.circle", value: AppTab.read) {
                        NavigationStack(path: $router.readPath) {
                            ReadView().readerDestination().paletteBars(palette)
                        }
                    }
                }
                .sheet(isPresented: $router.showSettings) {
                    SettingsView()
                }
                .task { await library.refreshPreferences() }
            } else {
                SignInView()
            }
        }
        .environment(\.palette, palette)
        .tint(palette.accent)
        .preferredColorScheme(palette.scheme)
        .onAppear { Chrome.apply(palette) }
        .onChange(of: palette) { _, next in Chrome.apply(next) }
        .overlay(alignment: .bottom) { ErrorToast() }
    }
}

/// A one-line error that fades after a few seconds.
private struct ErrorToast: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    var body: some View {
        if let message = library.lastError {
            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.fg)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.border))
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { library.lastError = nil }
                }
        }
    }
}

extension View {
    func readerDestination() -> some View {
        navigationDestination(for: ReaderRoute.self) { route in
            ReaderScreen(route: route)
        }
    }
}
