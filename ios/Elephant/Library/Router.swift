import Foundation
import Observation

enum AppTab: String, Hashable {
    case feed, later, read
}

/// An item to open in the reader. The rows' fallback state keeps the toolbar
/// right until the detail loads.
struct ReaderRoute: Hashable {
    var id: String
    var title: String = ""
}

@MainActor
@Observable
final class Router {
    var tab: AppTab = .feed
    var feedPath: [ReaderRoute] = []
    var laterPath: [ReaderRoute] = []
    var readPath: [ReaderRoute] = []
    var showSettings = false
    /// The item open beside the list on iPad, where the reader is a column
    /// of a split view rather than a page pushed onto a tab's stack.
    var selection: ReaderRoute?
    /// True while the window is wide enough for the split view (an iPad in
    /// either orientation, not Slide Over or a narrow Split View).
    private(set) var split = false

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

    func open(_ id: String) {
        let route = ReaderRoute(id: id)
        if split {
            selection = route
        } else {
            path = [route]
        }
    }

    /// Leaves the reader: pops the tab's stack, or empties the split view's
    /// reader column.
    func closeReader() {
        if split {
            selection = nil
        } else if !path.isEmpty {
            path.removeLast()
        }
    }

    /// Moves the open item across when the window changes between the tab
    /// layout and the split view, so resizing never closes what you're reading.
    func setSplit(_ wide: Bool) {
        guard wide != split else { return }
        split = wide
        if wide {
            selection = path.last
            feedPath = []
            laterPath = []
            readPath = []
        } else if let selection {
            path = [selection]
            self.selection = nil
        }
    }

    /// The current tab's navigation stack.
    private var path: [ReaderRoute] {
        get {
            switch tab {
            case .feed: feedPath
            case .later: laterPath
            case .read: readPath
            }
        }
        set {
            switch tab {
            case .feed: feedPath = newValue
            case .later: laterPath = newValue
            case .read: readPath = newValue
            }
        }
    }
}
