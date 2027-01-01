import AppKit
import ElephantKit
import SwiftUI

@main
struct ElephantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let library = Library.shared

    init() {
        Typography.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup("elephant", id: "main") {
            MainWindow()
                .environment(library)
        }
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            ToolbarCommands()
            InspectorCommands()
            TextEditingCommands()
            AppCommands(library: library)
        }

        // An article in a window of its own: double-click a row, or
        // File > Open in New Window.
        WindowGroup("Article", id: "reader", for: String.self) { $id in
            if let id {
                ReaderWindow(itemID: id)
                    .environment(library)
            }
        }
        .defaultSize(width: 820, height: 940)
        .windowToolbarStyle(.unifiedCompact)
        .commandsRemoved()

        Settings {
            SettingsView()
                .environment(library)
        }

        Window("Save Link", id: "save-link") {
            SaveLinkView()
                .environment(library)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commandsRemoved()
    }
}

extension Library {
    /// One library for every window, the Services menu and URL handling.
    static let shared = Library()
}

/// App-level hooks SwiftUI doesn't offer: the Services menu provider and
/// following dark mode for the Auto theme.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appearanceObservation: NSKeyValueObservation?
    private let services = ServiceProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
        MainActor.assumeIsolated {
            Library.shared.systemDark = Library.systemIsDark
        }
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            Task { @MainActor in Library.shared.systemDark = Library.systemIsDark }
        }
    }

    /// Pages saved to Later elsewhere download without its list being open.
    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated { Library.shared.changes.flush() }
        Task { @MainActor in await Library.shared.downloads.refresh(every: 300) }
    }

    /// Reading apps stay open with no windows, like Mail; clicking the Dock
    /// icon brings the main window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Services > Save Link to elephant Later, from any app with a link or a
/// selected URL.
final class ServiceProvider: NSObject {
    @objc func saveLinkToLater(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let url = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
            ?? pasteboard.string(forType: .string).flatMap { LinkParser.firstURL(in: $0) }
        guard let url else {
            error.pointee = "No link was selected." as NSString
            return
        }
        Task { @MainActor in
            await Library.shared.saveLink(url, mode: .later)
        }
    }
}

enum LinkParser {
    /// The first http(s) link in some text.
    static func firstURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https", url.host() != nil { return url }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return detector.matches(in: trimmed, range: range)
            .compactMap(\.url)
            .first { $0.scheme == "http" || $0.scheme == "https" }
    }
}
