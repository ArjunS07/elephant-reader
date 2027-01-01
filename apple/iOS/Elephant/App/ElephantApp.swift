import BackgroundTasks
import ElephantKit
import SwiftUI

@main
struct ElephantApp: App {
    @State private var library = Library()
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Fonts.registerBundled()
        ReaderWarmup.start()
        LateSend.register(library.changes)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(router)
                .onOpenURL { url in
                    // The share sheet's Read now leaves its item pending in
                    // case this open never happens; it did.
                    if url.host() == "item", url.pathComponents.dropFirst().first == AccountStore.pendingOpenItem {
                        AccountStore.pendingOpenItem = nil
                    }
                    router.handle(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { LateSend.schedule(library.changes) }
                    guard phase == .active else { return }
                    library.changes.flush()
                    openPending()
                    Task { await library.downloads.refresh() }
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
        // Read now saves articles to Later until you finish them.
        router.tab = .later
        router.open(id)
    }
}

/// Sends what was done offline once the phone has a connection again, even if
/// the app isn't opened: read on a plane, and the Mac knows when you land.
@MainActor
enum LateSend {
    /// Also in Info.plist's BGTaskSchedulerPermittedIdentifiers.
    nonisolated private static let id = "elephant.send-changes"

    static func register(_ changes: Changes) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            MainActor.assumeIsolated {
                let work = Task {
                    await changes.flushed()
                    // No connection after all: ask for another go.
                    schedule(changes)
                    task.setTaskCompleted(success: !changes.hasPending)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
    }

    static func schedule(_ changes: Changes) {
        guard changes.hasPending else { return }
        let request = BGProcessingTaskRequest(identifier: id)
        request.requiresNetworkConnectivity = true
        try? BGTaskScheduler.shared.submit(request)
    }
}
