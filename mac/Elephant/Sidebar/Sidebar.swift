import ElephantKit
import SwiftUI

/// The source list: the feed and its folders, the reading lists, and
/// Sources. Sync status sits at the bottom, like Mail's activity.
struct Sidebar: View {
    @Environment(Library.self) private var library
    @Environment(Navigator.self) private var navigator

    var body: some View {
        @Bindable var navigator = navigator
        List(selection: Binding<SidebarItem?>(get: { navigator.sidebar }, set: { item in
            // Switching lists empties the item table; do it after this
            // table's own selection change, not inside it.
            guard let item else { return }
            DispatchQueue.main.async { navigator.sidebar = item }
        })) {
            Section("Feed") {
                Label("Inbox", systemImage: "tray")
                    .tag(SidebarItem.inbox)
                ForEach(library.folders.filter { !$0.isInbox }) { folder in
                    Label(folder.name, systemImage: "folder")
                        .tag(SidebarItem.feed(folder: folder.id))
                }
            }
            Section("Library") {
                ForEach([SidebarItem.later, .read, .favorites, .trash], id: \.self) { item in
                    Label(item.title, systemImage: item.systemImage)
                        .tag(item)
                        .dropDestination(for: String.self) { ids, _ in
                            drop(ids, on: item)
                        }
                }
            }
            Section {
                Label("Sources", systemImage: SidebarItem.sources.systemImage)
                    .tag(SidebarItem.sources)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: library.palette.sidebar).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SyncFooter()
        }
    }

    /// Rows dragged from the list onto Later, Read, Favorites or Trash.
    private func drop(_ ids: [String], on item: SidebarItem) -> Bool {
        let rows = navigator.rows.filter { ids.contains($0.id) }
        guard !rows.isEmpty else { return false }
        let undo = NSApp.keyWindow?.undoManager
        for row in rows {
            switch item {
            case .later: library.saveLater(row, undo: undo)
            case .read: library.markRead(row, undo: undo)
            case .favorites: if !library.state(for: row).isFavorite { library.toggleFavorite(row, undo: undo) }
            case .trash: library.trash(row, undo: undo)
            default: return false
            }
        }
        return true
    }
}

/// "Updated 5 min ago", or sync progress while the server fetches.
private struct SyncFooter: View {
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 8) {
            if let sync = library.sync, sync.running {
                ProgressView(value: Double(sync.completed), total: Double(max(sync.total, 1)))
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Syncing \(sync.completed) of \(sync.total)")
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(updatedText(now: context.date))
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func updatedText(now: Date) -> String {
        let newest = library.sources.compactMap(\.lastFetchedAt).max()
        guard let newest else { return "" }
        return "Updated \(Formatting.relative(newest, now: now))"
    }
}
