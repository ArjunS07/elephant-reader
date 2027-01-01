import ElephantKit
import Foundation

/// Where you are in the app: everything that should be as you left it when
/// you come back to a section or reopen the app. Views read and change it
/// here and keep none of it themselves, because a view goes away when you
/// switch sections on iPad, and the whole app does when iOS needs its memory.
struct Place: Codable, Equatable {
    var tab = AppTab.feed
    /// The article open in each tab on iPhone.
    var open: [AppTab: ReaderRoute] = [:]
    /// The article open beside the list on iPad.
    var selection: ReaderRoute?
    /// The iPad's side-by-side layout, and the reader taking all of it.
    var split = false
    var fullScreen = false

    /// A folder id; Inbox is the whole feed.
    var feedFolder = Folder.inboxID
    /// nil follows the newest day.
    var feedDay: String?
    var laterDownloadedOnly = false
    var readScope = ReadList.Scope.read
    var readQuery = ""
    var highlightColor: String?
    var sourceFormat: String?
    var sourceQuery = ""
}

/// The place, and how far down each list is, on disk.
struct SavedPlace: Codable {
    var place = Place()
    var scroll = ScrollAnchors()

    private static let key = "place"

    static func load() -> SavedPlace {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedPlace.self, from: $0) } ?? SavedPlace()
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
