import AppKit
import ElephantKit
import SwiftUI

extension FocusedValues {
    /// The key window's navigation, for menu commands.
    @Entry var navigator: Navigator?
    /// The item in the key window's reader (also in an article window).
    @Entry var readerItem: ItemRow?
}

/// The menu bar. Item commands act on the reader's article, else on the
/// list selection, in the key window.
struct AppCommands: Commands {
    let library: Library
    @FocusedValue(\.navigator) private var navigator
    @FocusedValue(\.readerItem) private var readerItem
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    /// The items a command applies to.
    private var targets: [ItemRow] {
        if let readerItem { return [readerItem] }
        return navigator?.selectedRows ?? []
    }

    private var single: ItemRow? { targets.count == 1 ? targets.first : nil }
    private var undo: UndoManager? { NSApp.keyWindow?.undoManager }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Save Link…") { openWindow(id: "save-link") }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            Button("Open in New Window") {
                if let single { openWindow(id: "reader", value: single.id) }
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(single == nil)
            Button("Open Original in Browser") {
                if let url = single?.item.originalURL { openURL(url) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(single?.item.originalURL == nil)
            Button("Open Discussion") {
                if let url = single?.item.discussionURL { openURL(url) }
            }
            .disabled(single?.item.discussionURL == nil)
            Divider()
            Button("Copy Link") {
                guard let url = single?.item.originalURL else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([url as NSURL])
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(single?.item.originalURL == nil)
        }

        CommandMenu("Item") {
            let allRead = !targets.isEmpty && targets.allSatisfy { library.state(for: $0).isRead }
            Button(allRead ? "Mark as Unread" : "Mark as Read") {
                for row in targets { allRead ? library.markUnread(row, undo: undo) : library.markRead(row, undo: undo) }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(targets.isEmpty)

            let allLater = !targets.isEmpty && targets.allSatisfy { library.state(for: $0).inLater }
            Button(allLater ? "Remove from Later" : "Read Later") {
                for row in targets { allLater ? library.removeLater(row, undo: undo) : library.saveLater(row, undo: undo) }
            }
            .keyboardShortcut("l", modifiers: [.command])
            .disabled(targets.isEmpty)

            let allFavorite = !targets.isEmpty && targets.allSatisfy { library.state(for: $0).isFavorite }
            Button(allFavorite ? "Unfavorite" : "Favorite") {
                for row in targets where library.state(for: row).isFavorite == allFavorite { library.toggleFavorite(row, undo: undo) }
            }
            .keyboardShortcut("d", modifiers: [.command])
            .disabled(targets.isEmpty)

            Divider()
            Button("Highlight Selection") {
                NSApp.sendAction(#selector(ArticleTextView.highlightSelection(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()

            let allTrashed = !targets.isEmpty && targets.allSatisfy { library.state(for: $0).isTrashed }
            Button(allTrashed ? "Restore from Trash" : "Move to Trash") {
                for row in targets { allTrashed ? library.restore(row, undo: undo) : library.trash(row, undo: undo) }
            }
            .keyboardShortcut(.delete, modifiers: [.command])
            .disabled(targets.isEmpty)

            Button("Mark All as Read") {
                if let navigator { library.markAllRead(navigator.visibleRows, undo: undo) }
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(navigator?.sidebar.isList != true)
        }

        CommandMenu("Go") {
            Button("Feed") { navigator?.sidebar = .inbox }
                .keyboardShortcut("1", modifiers: [.command])
            Button("Later") { navigator?.sidebar = .later }
                .keyboardShortcut("2", modifiers: [.command])
            Button("Read") { navigator?.sidebar = .read }
                .keyboardShortcut("3", modifiers: [.command])
            Button("Favorites") { navigator?.sidebar = .favorites }
                .keyboardShortcut("4", modifiers: [.command])
            Button("Highlights") { navigator?.sidebar = .highlights }
                .keyboardShortcut("5", modifiers: [.command])
            Button("Trash") { navigator?.sidebar = .trash }
                .keyboardShortcut("6", modifiers: [.command])
            Button("Sources") { navigator?.sidebar = .sources }
                .keyboardShortcut("7", modifiers: [.command])
            Divider()
            // Plain j and k work in the list and the reader; these are the
            // menu's own, so they show up in Help search.
            Button("Next Item") { navigator?.step(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(navigator?.neighbor(1) == nil)
            Button("Previous Item") { navigator?.step(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(navigator?.neighbor(-1) == nil)
            Divider()
            Button("Previous Day") { navigator?.older() }
                .keyboardShortcut("[", modifiers: [.command])
                .disabled(navigator?.canGoOlder != true)
            Button("Next Day") { navigator?.newer() }
                .keyboardShortcut("]", modifiers: [.command])
                .disabled(navigator?.canGoNewer != true)
            Button("Today") { navigator?.newest() }
                .keyboardShortcut("t", modifiers: [.command])
        }

        CommandGroup(before: .toolbar) {
            Button("Refresh") {
                library.syncAll()
                Task { await navigator?.load() }
            }
            .keyboardShortcut("r", modifiers: [.command])
            Divider()
            Button("Bigger Text") { library.setFontSize(library.preferences.fontSize + 1) }
                .keyboardShortcut("+", modifiers: [.command])
            Button("Smaller Text") { library.setFontSize(library.preferences.fontSize - 1) }
                .keyboardShortcut("-", modifiers: [.command])
            Button("Default Text Size") { library.setFontSize(Preferences.standard.fontSize) }
                .keyboardShortcut("0", modifiers: [.command])
            Picker("Theme", selection: Binding(get: { library.preferences.theme }, set: { library.setTheme($0) })) {
                ForEach(Preferences.themes, id: \.self) { Text($0.capitalized).tag($0) }
            }
            Picker("Font", selection: Binding(get: { library.preferences.fontFamily }, set: { library.setFont($0) })) {
                ForEach(Preferences.fonts, id: \.self) { Text(Typography.label($0)).tag($0) }
            }
            Picker("Column Width", selection: Binding(get: { library.preferences.columnWidth }, set: { library.setColumnWidth($0) })) {
                ForEach(Preferences.columnWidths, id: \.self) { Text($0.capitalized).tag($0) }
            }
            Divider()
            Button(navigator?.focusMode == true ? "Exit Focus Mode" : "Focus Mode") {
                withAnimation { navigator?.focusMode.toggle() }
            }
            .keyboardShortcut("f", modifiers: [.command, .control, .shift])
            .disabled(navigator == nil)
            Divider()
        }
    }
}
