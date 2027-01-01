import AppKit
import ElephantKit
import SwiftUI

/// One list row. Every mark answers a question the list itself doesn't
/// (Shelf.List.showsMark): the dimmed title shows read state only where a
/// list mixes read and unread, and the Later and Favorite marks only appear
/// outside those lists.
struct ItemRowView: View {
    let row: ItemRow
    let state: ItemState
    let list: Shelf.List
    var marksDownload = false
    @Environment(Library.self) private var library

    private var showsReadState: Bool { list.showsMark(.read) }

    var body: some View {
        let dim = showsReadState && state.isRead
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(byline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(dateLabel)
                    .font(Typography.mono(10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            Text("\(row.item.title)\(kindGlyph)")
                .font(Typography.display(14.5, weight: dim ? .regular : .semibold))
                .foregroundStyle(dim ? .secondary : .primary)
                .lineLimit(3)
            if list.showsExcerpt, let excerpt {
                Text(excerpt)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !meta.isEmpty || marks {
                HStack(spacing: 6) {
                    if !meta.isEmpty { Text(meta) }
                    Spacer(minLength: 0)
                    if let downloadSymbol { Image(systemName: downloadSymbol).accessibilityLabel(downloadSymbol.hasSuffix("fill") ? "Downloaded" : "Downloading") }
                    if state.isFavorite, list.showsMark(.favorite) { Image(systemName: "star.fill") }
                    if state.inLater, list.showsMark(.later) { Image(systemName: "bookmark.fill") }
                }
                .font(Typography.mono(10.5))
                .foregroundStyle(.tertiary)
                .padding(.top, 1)
            }
        }
        .padding(.vertical, 5)
        .padding(.leading, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(showsReadState ? (state.isRead ? "Read" : "Unread") : "")
    }

    /// Filled once downloaded, an outline while it waits.
    private var downloadSymbol: String? {
        guard marksDownload else { return nil }
        if library.downloads.contains(row.id) { return "arrow.down.circle.fill" }
        return library.downloads.isWaiting(row.id) ? "arrow.down.circle.dotted" : nil
    }

    private var marks: Bool {
        downloadSymbol != nil || (state.isFavorite && list.showsMark(.favorite)) || (state.inLater && list.showsMark(.later))
    }

    private var byline: String {
        if let lab = row.labLine { return lab }
        return row.bylineParts.joined(separator: " · ")
    }

    /// The time the list sorts by. The feed is one day, so the time of day.
    private var dateLabel: String {
        if list == .feed { return Formatting.time(row.item.publishedAt) }
        return Formatting.shortDate(list.date(row, state))
    }

    private var excerpt: String? {
        let text = (row.item.excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        let plain = row.item.plainText.prefix(280).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    /// Duration, points, quotes, highlights, and reading progress where it
    /// is partial.
    private var meta: String {
        var parts = row.metaParts
        if !state.isRead, state.readProgress > 0.02, state.readProgress < 0.98 {
            parts.append("\(Int((state.readProgress * 100).rounded()))%")
        }
        return parts.joined(separator: "  ")
    }

    /// A glyph after titles that don't open in the reader.
    private var kindGlyph: Text {
        let symbol: String?
        if row.item.isPodcast { symbol = "headphones" }
        else if row.item.isVideo { symbol = "play.rectangle" }
        else if !row.item.opensInReader { symbol = "arrow.up.right" }
        else { symbol = nil }
        guard let symbol else { return Text("") }
        return Text("\u{00A0}\u{00A0}\(Text(Image(systemName: symbol)).font(.caption).foregroundColor(.secondary))")
    }
}

/// Download or Remove Download, for the articles among rows in Later. Once
/// downloaded there's nothing to offer while the setting keeps all of Later
/// downloaded: they would come straight back.
struct DownloadCommand: View {
    let rows: [ItemRow]
    let library: Library

    var body: some View {
        let articles = rows.filter { Shelf.List.later.contains(library.state(for: $0)) && $0.item.readsInApp }
        let missing = articles.filter { !library.downloads.contains($0.id) }
        if !missing.isEmpty {
            // Each goes to the front of the queue, so the last one first.
            Button("Download") { for row in missing.reversed() { library.downloads.download(row.id) } }
        } else if !articles.isEmpty, !library.downloads.everything {
            Button("Remove Download") { for row in articles { library.downloads.remove(row.id) } }
        }
    }
}

/// Right-click menu for one or more rows.
struct ItemMenu: View {
    let rows: [ItemRow]
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @Environment(\.undoManager) private var undo

    var body: some View {
        if rows.isEmpty {
            EmptyView()
        } else {
            let single = rows.count == 1 ? rows.first : nil
            if let single {
                Button("Open in New Window") { openWindow(id: "reader", value: single.id) }
                if let url = single.item.discussionURL {
                    Button("Open Comments") { openURL(url) }
                }
                if let url = single.item.originalURL {
                    Button("Open Original") { openURL(url) }
                }
                if single.item.isPodcast, let url = single.overcastURL {
                    Button("Open in Overcast") { openURL(url) }
                }
                Divider()
            }
            // Only what the items take: a trashed item offers Restore alone.
            ForEach([(Shelf.Action.later, Shelf.Action.unlater), (.favorite, .unfavorite), (.read, .unread)], id: \.0) { on, off in
                let command = ItemCommand.pick(rows, library, on, off)
                if !command.rows.isEmpty {
                    Button(Library.actionName(command.action)) { command.run(library, undo) }
                }
            }
            DownloadCommand(rows: rows, library: library)
            Divider()
            if let single, let url = single.item.originalURL {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([url as NSURL])
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
                ShareLink(item: url, subject: Text(single.item.title)) { Text("Share…") }
                Divider()
            }
            let trash = ItemCommand.pick(rows, library, .trash, .restore)
            Button(trash.action == .restore ? "Restore" : "Move to Trash", role: trash.action == .restore ? nil : .destructive) {
                trash.run(library, undo)
            }
        }
    }
}
