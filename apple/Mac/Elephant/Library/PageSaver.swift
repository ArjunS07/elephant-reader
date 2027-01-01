import ElephantKit
import Foundation
import WebKit

/// A page as the Chrome extension's extract.js describes it.
struct CapturedPage: Sendable {
    var url: String
    var title: String
    var author = ""
    var siteName = ""
    var excerpt = ""
    var publishedTime = ""
    var lang = ""
    var html = ""
    var textLength = 0

    init(url: String, title: String) {
        self.url = url
        self.title = title
    }

    init?(dictionary: [String: Any]) {
        guard let url = dictionary["url"] as? String, !url.isEmpty else { return nil }
        self.url = url
        title = (dictionary["title"] as? String) ?? url
        author = (dictionary["author"] as? String) ?? ""
        siteName = (dictionary["siteName"] as? String) ?? ""
        excerpt = (dictionary["excerpt"] as? String) ?? ""
        publishedTime = (dictionary["publishedTime"] as? String) ?? ""
        lang = (dictionary["lang"] as? String) ?? ""
        html = (dictionary["html"] as? String) ?? ""
        textLength = (dictionary["textLength"] as? NSNumber)?.intValue ?? 0
    }

    /// A link with no article text, titled like the Chrome extension does.
    static func link(_ url: URL, title: String? = nil) -> CapturedPage {
        let fallback = ((url.host() ?? "").replacingOccurrences(of: "www.", with: "") + url.path())
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CapturedPage(url: url.absoluteString, title: (name?.isEmpty == false ? name! : fallback))
    }
}

enum SaveMode: String, Sendable {
    case later, read
}

/// Saves a link the way the Chrome extension and the iOS share sheet do:
/// fetch the page, run the extension's Readability extraction on it, and
/// send the article; pages it can't read are saved as links. Mirrors
/// apple/iOS/Shared/PageSaver.swift and uses the same generated Preprocess.js.
enum PageSaver {
    static let minReaderChars = 280

    static func body(for page: CapturedPage, mode: SaveMode) -> IngestBody {
        let reader = !page.html.isEmpty && page.textLength >= minReaderChars
        var metadata = ["kind": "generic", "savedWith": "mac"]
        if !page.siteName.isEmpty { metadata["siteName"] = page.siteName }
        if !page.publishedTime.isEmpty { metadata["originalPublishedAt"] = page.publishedTime }
        if !page.lang.isEmpty { metadata["lang"] = page.lang }
        // Read now on an article goes to Later and the reader marks it read
        // at the end; a page saved as a link counts as read straight away.
        let state = mode == .later || reader
            ? IngestBody.InitialState(inLater: true)
            : IngestBody.InitialState(readAt: Formatting.timestamp())
        return IngestBody(
            canonicalUrl: page.url,
            title: String(page.title.prefix(500)),
            openMode: reader ? "reader" : "external",
            author: page.author.isEmpty ? nil : page.author,
            excerpt: page.excerpt.isEmpty ? nil : String(page.excerpt.prefix(600)),
            contentHtml: reader ? page.html : nil,
            metadata: metadata,
            initialState: state)
    }

    @MainActor
    static func capture(_ url: URL, title: String? = nil) async -> CapturedPage {
        guard url.scheme == "https" || url.scheme == "http" else { return .link(url, title: title) }
        if let page = await PageExtractor().extract(url), page.textLength >= minReaderChars {
            return page
        }
        return .link(url, title: title)
    }
}

/// Loads fetched HTML into an offscreen web view with the page's own scripts
/// turned off, then runs Readability (Preprocess.js) in it.
@MainActor
final class PageExtractor: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, Never>?

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    func extract(_ url: URL) async -> CapturedPage? {
        guard let (html, finalURL) = await fetch(url),
              let script = Bundle.main.url(forResource: "Preprocess", withExtension: "js").flatMap({ try? String(contentsOf: $0, encoding: .utf8) })
        else { return nil }

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 900), configuration: config)
        webView.navigationDelegate = self
        self.webView = webView
        defer {
            webView.stopLoading()
            self.webView = nil
        }

        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: finalURL)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                self?.finishLoading()
            }
        }

        let run = script + """
        ;(function () {
          var page = null
          ExtensionPreprocessingJS.run({ completionFunction: function (value) { page = value } })
          return page
        })()
        """
        let result: [String: Any]? = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(run) { value, _ in
                continuation.resume(returning: value as? [String: Any])
            }
        }
        return result.flatMap(CapturedPage.init(dictionary:))
    }

    private func fetch(_ url: URL) async -> (String, URL)? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              (http.mimeType ?? "text/html").contains("html"), data.count < 8_000_000 else { return nil }
        let encoding: String.Encoding = {
            guard let name = http.textEncodingName else { return .utf8 }
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard cf != kCFStringEncodingInvalidId else { return .utf8 }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }()
        guard let html = String(data: data, encoding: encoding) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return (html, http.url ?? url)
    }

    private func finishLoading() {
        loaded?.resume()
        loaded = nil
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in finishLoading() }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in finishLoading() }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in finishLoading() }
    }
}

extension Library {
    /// Saves a link to Later (or as read), then refreshes open lists.
    @discardableResult
    func saveLink(_ url: URL, title: String? = nil, mode: SaveMode) async -> Item? {
        guard let client else {
            lastError = "Sign in to elephant first."
            return nil
        }
        let page = await PageSaver.capture(url, title: title)
        do {
            let item = try await client.ingest(PageSaver.body(for: page, mode: mode))
            setNeedsRefresh()
            if mode == .later || item.opensInReader { downloads.saved(item.id) }
            return item
        } catch {
            report(error)
            return nil
        }
    }
}
