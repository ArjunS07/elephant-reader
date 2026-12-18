import SwiftUI

enum ListContext {
    case feed, later, read
}

/// One row, after the web app's .item-row: a medium-weight title, a secondary
/// byline, a monospace meta line, and a two-line excerpt. Read rows dim.
struct ItemRowView: View {
    let row: ItemRow
    let context: ListContext
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    private var state: ItemState { library.state(for: row) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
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
                if context != .read, let excerpt = row.item.excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.subheadline)
                        .foregroundStyle(state.isRead ? palette.muted : palette.secondary)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            if state.isFavorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(palette.accent)
                    .padding(.top, 4)
                    .accessibilityLabel("Favorite")
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var title: some View {
        (Text(row.item.title)
            + kindGlyph)
            .font(.system(.body, weight: state.isRead ? .regular : .medium))
            .foregroundStyle(state.isRead ? palette.secondary : palette.fg)
            .multilineTextAlignment(.leading)
    }

    /// A small glyph after titles that leave the reader: headphones for
    /// Overcast, a play button for video, an arrow for other links.
    private var kindGlyph: Text {
        let symbol: String?
        switch row.openTarget {
        case .overcast: symbol = "headphones"
        case .web: symbol = row.item.isVideo ? "play.rectangle" : "arrow.up.right"
        case .reader: symbol = nil
        }
        guard let symbol else { return Text("") }
        return Text("\u{00A0}\u{00A0}") + Text(Image(systemName: symbol))
            .font(.caption)
            .foregroundColor(palette.muted)
    }

    private var metaLine: some View {
        var parts = [timeLabel]
        parts += row.metaParts
        if context == .later, state.readProgress > 0.01 {
            parts.append("\(Int((state.readProgress * 100).rounded()))%")
        }
        return Text(parts.filter { !$0.isEmpty }.joined(separator: "   "))
            .font(Typography.mono())
            .foregroundStyle(palette.muted)
            .lineLimit(1)
    }

    private var timeLabel: String {
        switch context {
        // The feed shows one day, so publish time is enough.
        case .feed: return Formatting.time(row.item.publishedAt)
        case .later: return Formatting.shortDate(state.savedAt ?? row.item.publishedAt)
        case .read: return Formatting.shortDate(state.readAt ?? row.item.publishedAt)
        }
    }
}

/// Swipe actions, a long-press menu, and tap-to-open for a row. Read and Later
/// are exclusive, so the actions offered depend on where the item is.
struct ItemRowActions: ViewModifier {
    let row: ItemRow
    let context: ListContext
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    private var state: ItemState { library.state(for: row) }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if state.inLater {
                    Button { library.removeLater(row.id, from: row.state) } label: {
                        Label("Remove", systemImage: "bookmark.slash")
                    }
                    .tint(palette.muted)
                } else {
                    Button { library.saveLater(row.id, from: row.state) } label: {
                        Label("Later", systemImage: "bookmark")
                    }
                    .tint(palette.accent)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if state.isRead {
                    Button { library.markUnread(row.id, from: row.state) } label: {
                        Label("Unread", systemImage: "circle")
                    }
                    .tint(palette.secondary)
                } else {
                    Button { library.markRead(row.id, from: row.state) } label: {
                        Label("Read", systemImage: "checkmark")
                    }
                    .tint(palette.scheme == .dark ? Color(hex: 0x4E4D5A) : palette.secondary)
                }
                Button { library.toggleFavorite(row.id, from: row.state) } label: {
                    Label(state.isFavorite ? "Unfavorite" : "Favorite", systemImage: state.isFavorite ? "star.slash" : "star")
                }
                .tint(palette.scheme == .dark ? Color(hex: 0x3A3944) : palette.muted)
            }
            .contextMenu {
                menu
            } preview: {
                ItemPreview(row: row)
                    .environment(\.palette, palette)
            }
            .sensoryFeedback(.success, trigger: state.inLater) { old, new in !old && new }
            .sensoryFeedback(.impact(weight: .light), trigger: state.readAt) { old, new in old == nil && new != nil }
    }

    @ViewBuilder private var menu: some View {
        if state.isRead {
            Button { library.saveLater(row.id, from: row.state) } label: { Label("Move to Later", systemImage: "bookmark") }
            Button { library.markUnread(row.id, from: row.state) } label: { Label("Mark Unread", systemImage: "circle") }
        } else if state.inLater {
            Button { library.markRead(row.id, from: row.state) } label: { Label("Mark Read", systemImage: "checkmark") }
            Button { library.removeLater(row.id, from: row.state) } label: { Label("Remove from Later", systemImage: "bookmark.slash") }
        } else {
            Button { library.saveLater(row.id, from: row.state) } label: { Label("Read Later", systemImage: "bookmark") }
            Button { library.markRead(row.id, from: row.state) } label: { Label("Mark Read", systemImage: "checkmark") }
        }
        Button { library.toggleFavorite(row.id, from: row.state) } label: {
            Label(state.isFavorite ? "Remove from Favorites" : "Favorite", systemImage: state.isFavorite ? "star.slash" : "star")
        }
        Divider()
        if row.item.isPodcast {
            if let overcast = row.overcastURL {
                Button { ExternalOpener.openOvercast(overcast) { router.open(row.id) } } label: {
                    Label("Open in Overcast", systemImage: "headphones")
                }
            }
            Button { router.open(row.id) } label: { Label("Show Notes", systemImage: "doc.text") }
        }
        if let url = URL(string: row.item.canonicalUrl) {
            Button { ExternalOpener.openWeb(url) } label: { Label("Open Original", systemImage: "safari") }
            ShareLink(item: url, subject: Text(row.item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        if let raw = row.item.discussionUrl, let url = URL(string: raw) {
            Button { ExternalOpener.openWeb(url) } label: { Label("Discussion", systemImage: "bubble.left") }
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

/// Opens a row: the reader, Overcast, or the web. Opening an item never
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
            case .overcast(let url):
                ExternalOpener.openOvercast(url) { router.open(row.id) }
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
