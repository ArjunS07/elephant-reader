import SafariServices
import SwiftUI
import UIKit

/// Where tapping an item goes.
enum OpenTarget {
    case reader
    case overcast(URL, fallback: URL?)
    case web(URL)
}

extension ItemRow {
    var openTarget: OpenTarget {
        if item.isPodcast, let overcast = overcastURL {
            return .overcast(overcast, fallback: URL(string: item.actionUrl))
        }
        if item.opensInReader { return .reader }
        if let url = URL(string: item.actionUrl) ?? URL(string: item.canonicalUrl) { return .web(url) }
        return .reader
    }

    /// The best Overcast link for a podcast item: an episode link if the
    /// server found one, else the show's overcast.fm page (a universal link
    /// that opens the Overcast app), else Overcast's add-podcast URL for the
    /// show's feed.
    var overcastURL: URL? {
        let meta = item.metadata
        for key in ["overcastEpisodeUrl", "overcastUrl"] {
            if let raw = meta[key]?.string, let url = URL(string: raw) { return url }
        }
        if let raw = source.config?["overcastUrl"]?.string, let url = URL(string: raw) { return url }
        if let feed = source.feedUrl, !feed.isEmpty,
           let encoded = feed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            return URL(string: "overcast://x-callback-url/add?url=\(encoded)")
        }
        return nil
    }
}

@MainActor
enum ExternalOpener {
    /// Opens an overcast.fm page in the Overcast app when it is installed
    /// (universal link), and in the browser otherwise.
    static func openOvercast(_ url: URL, fallback: URL?) {
        if url.scheme == "overcast" {
            UIApplication.shared.open(url) { opened in
                if !opened, let fallback { openWeb(fallback) }
            }
            return
        }
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
            if !opened { openWeb(url) }
        }
    }

    /// Opens a web page in an app that claims it (YouTube, X, …), else in an
    /// in-app Safari view.
    static func openWeb(_ url: URL) {
        guard url.scheme == "http" || url.scheme == "https" else {
            UIApplication.shared.open(url)
            return
        }
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
            if !opened { presentSafari(url) }
        }
    }

    static func presentSafari(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .done
        top.present(safari, animated: true)
    }
}
