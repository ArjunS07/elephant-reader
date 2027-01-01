import ElephantKit
import SwiftUI

/// The list a row is in. Shelf decides what the row marks there.
typealias ListContext = Shelf.List

/// One row, after the web app's .item-row: a medium-weight title, a secondary
/// byline, a monospace meta line, and a two-line excerpt. A row marks only
/// what can differ from the rows around it: read rows dim where the list
/// mixes read and unread, and the star shows outside Favorites.
struct ItemRowView: View {
    let row: ItemRow
    let context: ListContext
    var marksDownload = false
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    private var state: ItemState { library.state(for: row) }
    private var dim: Bool { context.showsMark(.read) && state.isRead }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                title
                if !row.bylineParts.isEmpty {
                    Text(row.bylineParts.joined(separator: "  "))
                        .font(.subheadline)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                }
                if let lab = row.labLine {
                    Text(lab)
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(1)
                }
                metaLine
                if context.showsExcerpt, let excerpt = Self.plain(row.item.excerpt), !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.subheadline)
                        .foregroundStyle(dim ? palette.muted : palette.secondary)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            if state.isFavorite, context.showsMark(.favorite) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(palette.accent)
                    .padding(.top, 4)
                    .accessibilityLabel("Favorite")
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    /// Excerpts made from Markdown can start with its markup ("## Tactile
    /// models"); show the words only.
    static func plain(_ excerpt: String?) -> String? {
        guard let excerpt else { return nil }
        return excerpt
            .replacingOccurrences(of: #"(^|\s)#{1,6}\s+|^(>|[-*+])\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`]{1,3}([^*_`]+)[*_`]{1,3}"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var title: some View {
        (Text(row.item.title)
            + kindGlyph)
            .font(.system(.body, weight: dim ? .regular : .medium))
            .foregroundStyle(dim ? palette.secondary : palette.fg)
            .multilineTextAlignment(.leading)
    }

    /// A small glyph after titles that leave the reader: a play button for
    /// video, an arrow for other links.
    private var kindGlyph: Text {
        let symbol: String?
        switch row.openTarget {
        case .web: symbol = row.item.isVideo ? "play.rectangle" : "arrow.up.right"
        case .reader: symbol = nil
        }
        guard let symbol else { return Text("") }
        return Text("\u{00A0}\u{00A0}") + Text(Image(systemName: symbol))
            .font(.caption)
            .foregroundColor(palette.muted)
    }

    /// The row's comments button sits over the meta line's end and shows
    /// the count itself.
    private var hasDiscussion: Bool { row.item.discussionURL != nil }

    private var metaLine: some View {
        var parts = [timeLabel]
        parts += row.metaParts.filter { !(hasDiscussion && $0.hasSuffix(" comments")) }
        if context == .later, state.readProgress > 0.01 {
            parts.append("\(Int((state.readProgress * 100).rounded()))%")
        }
        return (Text(parts.filter { !$0.isEmpty }.joined(separator: "   ")) + downloadGlyph)
            .font(Typography.mono())
            .foregroundStyle(palette.muted)
            .lineLimit(1)
            .padding(.trailing, hasDiscussion ? 64 : 0)
    }

    /// Filled once downloaded, an outline while it waits.
    private var downloadGlyph: Text {
        guard marksDownload else { return Text("") }
        if library.downloads.contains(row.id) {
            return Text("   ") + Text(Image(systemName: "arrow.down.circle.fill")).accessibilityLabel("Downloaded")
        }
        if library.isDownloading(row.id) {
            return Text("   ") + Text(Image(systemName: "arrow.down.circle.dotted")).accessibilityLabel("Downloading")
        }
        return Text("")
    }

    /// The time the list sorts by. The feed shows one day, so the time of day.
    private var timeLabel: String {
        if context == .feed { return Formatting.time(row.item.publishedAt) }
        return Formatting.shortDate(context.date(row, state))
    }
}

/// A long-press menu and tap-to-open for a row, plus swipe actions outside
/// the feed like Instapaper's and Mail's (in the feed a sideways swipe
/// changes the day, so feed rows have none; Move to Trash is in the
/// long-press menu). Every action comes from Shelf.available, so a swipe
/// never offers what the item already is, and a trashed item only restores.
struct ItemRowActions: ViewModifier {
    let row: ItemRow
    let context: ListContext
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    private var state: ItemState { library.state(for: row) }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                menu
            } preview: {
                ItemPreview(row: row)
                    .environment(\.palette, palette)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if context != .feed, let action = Shelf.toggle(state, .read, .unread) {
                    Button { library.perform(row.id, action, from: row.state) } label: {
                        action == .read ? Label("Read", systemImage: "checkmark") : Label("Unread", systemImage: "circle")
                    }
                    .tint(palette.accent)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if context == .feed {
                    EmptyView()
                } else if Shelf.can(state, .restore) {
                    Button { library.restore(row.id, from: row.state) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
                        .tint(palette.accent)
                } else if context.fixed[.later] == true {
                    // Leaving Later is this list's own action, so it comes first.
                    laterSwipe
                    favoriteSwipe
                    trashSwipe
                } else {
                    favoriteSwipe
                    trashSwipe
                    laterSwipe
                }
            }
            .sensoryFeedback(.success, trigger: state.inLater) { old, new in !old && new }
            .sensoryFeedback(.impact(weight: .light), trigger: state.readAt) { old, new in old == nil && new != nil }
    }

    @ViewBuilder private var laterSwipe: some View {
        if let action = Shelf.toggle(state, .later, .unlater) {
            Button { library.perform(row.id, action, from: row.state) } label: {
                action == .later ? Label("Later", systemImage: "bookmark") : Label("Remove", systemImage: "bookmark.slash")
            }
            .tint(palette.muted)
        }
    }

    private var favoriteSwipe: some View {
        Button { library.toggleFavorite(row.id, from: row.state) } label: {
            Label(state.isFavorite ? "Unfavorite" : "Favorite", systemImage: state.isFavorite ? "star.slash" : "star")
        }
        .tint(Color(hex: 0xC28A32))
    }

    private var trashSwipe: some View {
        Button(role: .destructive) { library.trash(row.id, title: row.item.title, from: row.state) } label: {
            Label("Trash", systemImage: "trash")
        }
    }

    @ViewBuilder private var menu: some View {
        if state.isTrashed {
            Button { library.restore(row.id, from: row.state) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
        } else if state.isRead {
            Button { library.saveLater(row.id, from: row.state) } label: { Label("Move to Later", systemImage: "bookmark") }
            Button { library.markUnread(row.id, from: row.state) } label: { Label("Mark Unread", systemImage: "circle") }
        } else if state.inLater {
            Button { library.markRead(row.id, from: row.state) } label: { Label("Mark Read", systemImage: "checkmark") }
            Button { library.removeLater(row.id, from: row.state) } label: { Label("Remove from Later", systemImage: "bookmark.slash") }
        } else {
            Button { library.saveLater(row.id, from: row.state) } label: { Label("Read Later", systemImage: "bookmark") }
            Button { library.markRead(row.id, from: row.state) } label: { Label("Mark Read", systemImage: "checkmark") }
        }
        if !state.isTrashed {
            Button { library.toggleFavorite(row.id, from: row.state) } label: {
                Label(state.isFavorite ? "Remove from Favorites" : "Favorite", systemImage: state.isFavorite ? "star.slash" : "star")
            }
        }
        DownloadButton(item: row.item, state: state)
        Divider()
        if let url = URL(string: row.item.canonicalUrl) {
            Button { ExternalOpener.openWeb(url) } label: { Label("Open Original", systemImage: "safari") }
            ShareLink(item: url, subject: Text(row.item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        if let raw = row.item.discussionUrl, let url = URL(string: raw) {
            Button { ExternalOpener.openWeb(url) } label: { Label("Discussion", systemImage: "bubble.left") }
        }
        if !state.isTrashed {
            Divider()
            Button(role: .destructive) { library.trash(row.id, title: row.item.title, from: row.state) } label: {
                Label("Move to Trash", systemImage: "trash")
            }
        }
    }
}

/// Download or Remove Download, for an article in Later. A downloaded one
/// offers nothing while the setting keeps all of Later downloaded: it would
/// come straight back.
struct DownloadButton: View {
    let item: Item
    let state: ItemState
    @Environment(Library.self) private var library

    var body: some View {
        if state.inLater, !state.isTrashed, item.readsInApp {
            if !library.downloads.contains(item.id) {
                Button { library.download(item.id) } label: { Label("Download", systemImage: "arrow.down.circle") }
            } else if !library.downloadsLater {
                Button { library.removeDownload(item.id) } label: { Label("Remove Download", systemImage: "xmark.circle") }
            }
        }
    }
}

/// The long-press preview: title, byline and the excerpt or opening text.
private struct ItemPreview: View {
    let row: ItemRow
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(row.item.title)
                .font(Typography.display(22, relativeTo: .title2))
                .foregroundStyle(palette.fg)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Text(row.bylineParts.joined(separator: ", "))
                .font(Typography.mono(11))
                .foregroundStyle(palette.muted)
            Text(previewText)
                .font(.subheadline)
                .foregroundStyle(palette.secondary)
                .lineLimit(9)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 340, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.bg)
    }

    private var previewText: String {
        if let excerpt = row.item.excerpt, !excerpt.isEmpty { return excerpt }
        return String(row.item.plainText.prefix(600))
    }
}

extension View {
    func itemActions(_ row: ItemRow, context: ListContext) -> some View {
        modifier(ItemRowActions(row: row, context: context))
    }
}

/// Opens a row: the reader or the web. Opening an item never
/// marks it read; only reaching the end in the reader or Mark Read does.
struct OpenItemButton<Label: View>: View {
    let row: ItemRow
    @ViewBuilder var label: Label
    @Environment(Router.self) private var router

    var body: some View {
        Button {
            switch row.openTarget {
            case .reader:
                router.open(row.id)
                return
            case .web(let url):
                ExternalOpener.openWeb(url)
            }
        } label: {
            label
        }
        .buttonStyle(.plain)
    }
}

/// The open item's row stays tinted on iPad, where the reader sits beside
/// the list, so you can see where you are in it.
private struct RowBackground: ViewModifier {
    let id: String
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.listRowBackground(router.split && router.selection?.id == id ? palette.accentSoft : palette.bg)
    }
}

extension View {
    func rowBackground(_ row: ItemRow) -> some View {
        modifier(RowBackground(id: row.id))
    }
}

/// A list row: the item, which opens it, and beside it the discussion
/// button for items that have one (Hacker News comments), like the web
/// app's row. Two separate buttons, so each has its own tap target.
struct ItemListRow: View {
    let row: ItemRow
    let context: ListContext
    var marksDownload = false
    @Environment(\.palette) private var palette

    var body: some View {
        // On the meta line's end, where there's room, so titles keep the
        // full width.
        ZStack(alignment: .bottomTrailing) {
            OpenItemButton(row: row) { ItemRowView(row: row, context: context, marksDownload: marksDownload) }
            if let url = row.item.discussionURL {
                let count = row.item.metadata["commentCount"]?.number.map { Int($0) }
                Button { ExternalOpener.openWeb(url) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.left")
                        if let count { Text(Formatting.compactCount(count)).font(Typography.mono()) }
                    }
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    // On the meta line, with the tap area reaching above it.
                    .padding(.bottom, 9)
                    .frame(minWidth: 44, minHeight: 44, alignment: .bottomTrailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(count.map { "\($0) comments" } ?? "Comments")
            }
        }
        .itemActions(row, context: context)
        .rowBackground(row)
    }
}

/// Scrolls a list back to its first row when its tab is tapped again.
private struct ScrollsToTop: ViewModifier {
    let tab: AppTab
    let firstID: String?
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: router.scrollToTop[tab]) {
                guard let firstID else { return }
                withAnimation(.snappy) { proxy.scrollTo(firstID, anchor: .top) }
            }
        }
    }
}

extension View {
    func scrollsToTop(on tab: AppTab, firstID: String?) -> some View {
        modifier(ScrollsToTop(tab: tab, firstID: firstID))
    }
}
