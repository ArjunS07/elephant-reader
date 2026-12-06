import SwiftUI

@main
struct ElephantApp: App {
    @State private var library = Library()
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Fonts.registerBundled()
        Chrome.applyFonts()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(router)
                .onOpenURL { router.handle($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { openPending() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .elephantOpenPending)) { _ in openPending() }
                .onReceive(NotificationCenter.default.publisher(for: .elephantOpenTab)) { note in
                    if let raw = note.object as? String, let tab = AppTab(rawValue: raw) { router.tab = tab }
                }
        }
    }

    /// The share extension's and Shortcuts' Read now leave the saved item here
    /// when they cannot open it in the app themselves.
    private func openPending() {
        guard let id = AccountStore.pendingOpenItem else { return }
        AccountStore.pendingOpenItem = nil
        router.tab = .read
        router.open(id)
    }
}
