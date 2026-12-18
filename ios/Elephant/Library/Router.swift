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
        switch tab {
        case .feed: feedPath = [route]
        case .later: laterPath = [route]
        case .read: readPath = [route]
        }
    }
}
