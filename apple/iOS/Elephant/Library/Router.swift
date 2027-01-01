import ElephantKit
import ElephantUI
import Foundation
import Observation
import SwiftUI

enum AppTab: String, Hashable, Codable {
    case feed, later, read, sources
}

/// An item to open in the reader. The rows' fallback state keeps the toolbar
/// right until the detail loads.
struct ReaderRoute: Hashable, Codable {
    var id: String
    var title: String = ""
    /// A highlight to scroll to, when opened from the highlights list.
    var reveal: String?
}

@MainActor
@Observable
final class Router {
    /// Where you are, saved as it changes so reopening the app returns to it.
    var place: Place {
        didSet { if place != oldValue { setNeedsSave() } }
    }
    /// How far down each list is. Not observed: it changes as you scroll,
    /// and a list only reads it when it opens.
    @ObservationIgnored private var scroll: ScrollAnchors
    @ObservationIgnored private var saving: Task<Void, Never>?

    init() {
        let saved = SavedPlace.load()
        place = saved.place
        scroll = saved.scroll
        // Not with nothing open: full screen would be a blank page.
        if saved.place.fullScreen, saved.place.selection != nil { columns = .detailOnly }
    }

    var tab: AppTab {
        get { place.tab }
        set { place.tab = newValue }
    }
    var feedPath: [ReaderRoute] {
        get { stack(.feed) }
        set { place.open[.feed] = newValue.last }
    }
    var laterPath: [ReaderRoute] {
        get { stack(.later) }
        set { place.open[.later] = newValue.last }
    }
    var readPath: [ReaderRoute] {
        get { stack(.read) }
        set { place.open[.read] = newValue.last }
    }
    var showSettings = false
    /// The item open beside the list on iPad, where the reader is a column
    /// of a split view rather than a page pushed onto a tab's stack.
    var selection: ReaderRoute? {
        get { place.selection }
        set { place.selection = newValue }
    }
    /// True while the window is wide enough for the split view (an iPad in
    /// either orientation, not Slide Over or a narrow Split View).
    var split: Bool { place.split }
    /// The iPad split view's columns, the one record of what's showing.
    /// Full screen is just "the reader alone", so the toolbar button, the
    /// system's sidebar button and a swipe can never disagree about it.
    var columns: NavigationSplitViewVisibility = .doubleColumn {
        didSet { place.fullScreen = columns == .detailOnly }
    }
    /// True when the sidebar covers the list instead of sitting beside it
    /// (an iPad in portrait). Picking a section then closes it, like Mail.
    var sidebarOverlays = false

    /// The reader taking the whole window, toggled from its toolbar.
    var readerFullScreen: Bool {
        get { columns == .detailOnly }
        set { columns = newValue ? .detailOnly : .doubleColumn }
    }
    /// Each list's articles in the order it shows them, for the reader's
    /// next and previous. Items that open elsewhere are left out.
    private(set) var queues: [AppTab: [ReaderRoute]] = [:]
    /// Bumped when a list should scroll back to its top: tapping the tab
    /// you're already on, like every iOS app.
    private(set) var scrollToTop: [AppTab: Int] = [:]

    /// The tab bar's selection. Tapping the current tab again goes back to
    /// its list if an article is open, otherwise scrolls the list to the top.
    func select(_ next: AppTab) {
        // A covering sidebar has done its job once a section is picked; left
        // open, its dimmed backdrop swallows the next tap (the reader's full
        // screen button, say) just to close it.
        if split, sidebarOverlays, columns == .all { columns = .doubleColumn }
        guard next == tab else {
            tab = next
            return
        }
        if !path.isEmpty {
            path.removeAll()
        } else {
            scrollToTop[next, default: 0] += 1
        }
    }

    /// elephant://item/<id> opens an item, elephant://later and
    /// elephant://feed switch tabs. The share extension's Read now and the
    /// Shortcuts actions use these.
    func handle(_ url: URL) {
        guard url.scheme == "elephant" else { return }
        switch url.host() {
        case "item":
            let id = url.pathComponents.dropFirst().first ?? ""
            if !id.isEmpty { open(id) }
        case "later": tab = .later
        case "read": tab = .read
        case "feed": tab = .feed
        default: break
        }
    }

    func open(_ id: String, reveal: String? = nil) {
        let route = ReaderRoute(id: id, reveal: reveal)
        if split {
            selection = route
        } else {
            path = [route]
        }
    }

    /// The lists set this when they load. A list changing under an open
    /// article (it was marked read, so it left Later) keeps the order the
    /// lists loaded with until they load again.
    func setQueue(_ tab: AppTab, _ rows: [ItemRow]) {
        queues[tab] = rows.filter { $0.item.readsInApp }.map { ReaderRoute(id: $0.id, title: $0.item.title) }
    }

    /// The article open in the reader, on either layout.
    var current: ReaderRoute? { split ? selection : path.last }

    /// The article offset places from the open one in its list, if any.
    func neighbor(_ offset: Int) -> ReaderRoute? {
        guard let id = current?.id, let list = queues[tab], let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        let target = index + offset
        return list.indices.contains(target) ? list[target] : nil
    }

    /// Next (1) or previous (-1) article. Replaces the open one rather than
    /// pushing, so Back still returns to the list.
    func step(_ offset: Int) {
        guard let next = neighbor(offset) else { return }
        if split {
            selection = next
        } else if !path.isEmpty {
            path[path.count - 1] = next
        }
    }

    /// Leaves the reader: pops the tab's stack, or empties the split view's
    /// reader column.
    func closeReader() {
        if split {
            selection = nil
            // Nothing open: nothing to be full screen for.
            if readerFullScreen { columns = .doubleColumn }
        } else if !path.isEmpty {
            path.removeLast()
        }
    }

    /// Moves the open item across when the window changes between the tab
    /// layout and the split view, so resizing never closes what you're reading.
    func setSplit(_ wide: Bool) {
        guard wide != split else { return }
        place.split = wide
        if wide {
            selection = path.last
            place.open = [:]
        } else if let selection {
            // Sources has no articles of its own to go back to.
            if tab == .sources { tab = .feed }
            path = [selection]
            self.selection = nil
        }
    }

    /// The current tab's navigation stack.
    private var path: [ReaderRoute] {
        get { stack(tab) }
        set { if tab != .sources { place.open[tab] = newValue.last } }
    }

    /// A tab's stack is its list and at most one article.
    private func stack(_ tab: AppTab) -> [ReaderRoute] { place.open[tab].map { [$0] } ?? [] }

    // MARK: Saving the place

    /// Signed out: the next account starts at the beginning.
    func reset() {
        let split = place.split
        place = Place(split: split)
        scroll = ScrollAnchors()
        columns = .doubleColumn
        queues = [:]
        save()
    }

    /// Once things settle, so nothing is written while a list scrolls.
    private func setNeedsSave() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { save() }
        }
    }

    /// Now: the app is leaving the screen, where iOS may end it.
    func save() {
        var saved = SavedPlace(place: place, scroll: scroll)
        // Reopening returns to where you were in the article, not to the
        // highlight it was opened at.
        saved.place.selection?.reveal = nil
        for tab in saved.place.open.keys { saved.place.open[tab]?.reveal = nil }
        saved.save()
    }
}

extension Router: PlaceKeeper {
    func anchor(for list: String) -> ScrollAnchor? { scroll[list] }

    func remember(_ anchor: ScrollAnchor?, for list: String) {
        guard scroll[list] != anchor else { return }
        scroll[list] = anchor
        setNeedsSave()
    }
}
