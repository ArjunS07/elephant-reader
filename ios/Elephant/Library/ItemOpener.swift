import ElephantKit
import SafariServices
import SwiftUI
import UIKit

/// Where tapping an item goes.
enum OpenTarget {
    case reader
    case web(URL)
}

extension Item {
    /// Podcasts open their show notes in the reader, including rows saved
    /// with the retired "deeplink" mode.
    var readsInApp: Bool { opensInReader || isPodcast }
}

extension ItemRow {
    var openTarget: OpenTarget {
        if item.readsInApp { return .reader }
        if let url = URL(string: item.actionUrl) ?? URL(string: item.canonicalUrl) { return .web(url) }
        return .reader
    }
}

@MainActor
enum ExternalOpener {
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
        // In the app's palette rather than Safari's grey and blue.
        let palette = Palette.named(AccountStore.defaults.string(forKey: "theme") ?? "warm")
        safari.preferredBarTintColor = UIColor(palette.bg)
        safari.preferredControlTintColor = UIColor(palette.accent)
        safari.overrideUserInterfaceStyle = palette.scheme == .dark ? .dark : .light
        top.present(safari, animated: true)
    }
}
