import AppIntents
import ElephantKit
import Foundation

/// Shortcuts actions. "Save to Later" runs without opening the app, so it
/// works from the share sheet in Shortcuts, the Action button, or Back Tap.
struct SaveToLaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Save to elephant Later"
    static let description = IntentDescription("Saves a web page to Later in elephant, with the article text when it can be read.")

    @Parameter(title: "URL")
    var url: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$url) to Later")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let page = await PageSaver.capture(url)
        let item = try await PageSaver.save(page, mode: .later)
        return .result(value: item.id, dialog: "Saved \(item.title) to Later.")
    }
}

/// Saves the page as read and opens it in the reader.
struct ReadNowIntent: AppIntent {
    static let title: LocalizedStringResource = "Read Now in elephant"
    static let description = IntentDescription("Saves a web page to elephant and opens it in the reader.")
    static let openAppWhenRun = true

    @Parameter(title: "URL")
    var url: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Read \(\.$url) now")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let page = await PageSaver.capture(url)
        let item = try await PageSaver.save(page, mode: .read)
        AccountStore.pendingOpenItem = item.id
        NotificationCenter.default.post(name: .elephantOpenPending, object: nil)
        return .result()
    }
}

struct OpenLaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Open elephant Later"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .elephantOpenTab, object: AppTab.later.rawValue)
        return .result()
    }
}

struct ElephantShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenLaterIntent(), phrases: ["Open \(.applicationName) Later", "Show my \(.applicationName) reading list"], shortTitle: "Later", systemImageName: "bookmark")
        AppShortcut(intent: SaveToLaterIntent(), phrases: ["Save to \(.applicationName)"], shortTitle: "Save to Later", systemImageName: "bookmark.circle")
    }
}

extension Notification.Name {
    static let elephantOpenPending = Notification.Name("elephantOpenPending")
    static let elephantOpenTab = Notification.Name("elephantOpenTab")
}
