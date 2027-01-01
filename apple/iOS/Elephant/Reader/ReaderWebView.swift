import ElephantKit
import SwiftUI
import UIKit
import WebKit

/// Messages from Reader/reader.ts.
enum ReaderEvent {
    case progress(Double)
    case finished
    case highlight(quote: String, prefix: String, suffix: String)
    case tapHighlight(String)
    case scrolled(up: Bool)
    /// A tap on the page, away from links and highlights.
    case tap
}

/// What the reader page renders. Encoded as JSON for window.elephant.render.
struct ReaderPayload: Encodable, Equatable {
    var item: Item
    var source: Source
    var state: ItemState
    var highlights: [Highlight]
    /// Addresses of the images to load from DownloadedImages.
    var images: [String]
    var theme: String
    var font: String
    var fontSize: Double
    var lineHeight: Double
    var letterSpacing: Double
    /// A highlight to scroll to and pulse when the article opens.
    var reveal: String?
}

struct Appearance: Encodable, Equatable {
    var theme: String
    var font: String
    var fontSize: Double
    var lineHeight: Double
    var letterSpacing: Double
}

/// The article, rendered by the web app's own Markdown and highlight code
/// (Resources/Reader, built by apple/scripts/build-reader.mjs) in a web view.
struct ReaderWebView: UIViewRepresentable {
    let payload: ReaderPayload
    let background: Color
    let onEvent: (ReaderEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEvent: onEvent) }

    func makeUIView(context: Context) -> HighlightingWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakHandler(context.coordinator), name: "elephant")
        config.dataDetectorTypes = []
        config.setURLSchemeHandler(DownloadedImages(), forURLScheme: DownloadedImages.scheme)
        let webView = HighlightingWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        // Opaque, so WebKit's tiles composite without blending over the
        // screen behind them on every frame of a scroll. The alpha fade below
        // hides the page until it has painted, so it never flashes white.
        webView.isOpaque = true
        webView.backgroundColor = UIColor(background)
        webView.underPageBackgroundColor = UIColor(background)
        webView.scrollView.backgroundColor = UIColor(background)
        // The page pads itself for the status and navigation bars (see
        // reader-ios.css), so scroll position 0 is the top of the article
        // whether the bar is showing or not.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = true
        // Hidden until the article is in, so opening one never flashes an
        // empty page.
        webView.alpha = 0
        context.coordinator.webView = webView
        context.coordinator.pending = payload
        context.coordinator.load()
        return webView
    }

    func updateUIView(_ webView: HighlightingWebView, context: Context) {
        context.coordinator.onEvent = onEvent
        webView.backgroundColor = UIColor(background)
        webView.underPageBackgroundColor = UIColor(background)
        webView.scrollView.backgroundColor = UIColor(background)
        context.coordinator.update(payload)
    }

    static func dismantleUIView(_ webView: HighlightingWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "elephant")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onEvent: (ReaderEvent) -> Void
        weak var webView: WKWebView?
        var pending: ReaderPayload?
        private var rendered: ReaderPayload?
        private var ready = false
        /// Where the reader is now, for putting the article back.
        private var progress: Double?
        /// The page's process ended and the page hasn't been loaded since.
        private var lost = false
        /// Reloads since the app was last opened, so an article that keeps
        /// crashing the page doesn't reload forever.
        private var reloads = 0

        init(onEvent: @escaping (ReaderEvent) -> Void) {
            self.onEvent = onEvent
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        func load() {
            guard let page = Bundle.main.url(forResource: "reader", withExtension: "html", subdirectory: "Reader") else { return }
            lost = false
            webView?.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }

        func update(_ payload: ReaderPayload) {
            guard ready else {
                pending = payload
                return
            }
            guard let rendered else { return render(payload) }
            if rendered.item.id != payload.item.id || rendered.item.updatedAt != payload.item.updatedAt {
                render(payload)
                return
            }
            let appearance = Appearance(theme: payload.theme, font: payload.font, fontSize: payload.fontSize, lineHeight: payload.lineHeight, letterSpacing: payload.letterSpacing)
            let old = Appearance(theme: rendered.theme, font: rendered.font, fontSize: rendered.fontSize, lineHeight: rendered.lineHeight, letterSpacing: rendered.letterSpacing)
            if appearance != old { call("applyAppearance", appearance) }
            if payload.highlights != rendered.highlights { call("setHighlights", payload.highlights) }
            if let reveal = payload.reveal, reveal != rendered.reveal { call("reveal", reveal) }
            self.rendered = payload
        }

        private func render(_ payload: ReaderPayload) {
            if rendered?.item.id != payload.item.id { progress = nil }
            rendered = payload
            call("render", payload) { [weak self] in
                guard let view = self?.webView, view.alpha < 1 else { return }
                UIView.animate(withDuration: 0.15) { view.alpha = 1 }
            }
        }

        private func call(_ function: String, _ argument: some Encodable, then done: (() -> Void)? = nil) {
            guard let data = try? JSONEncoder().encode(argument), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.elephant.\(function)(\(json))") { _, _ in done?() }
        }

        // iOS can end the page's process, usually while the app is in the
        // background. Load the page again (didFinish puts the article back),
        // or wait until the app is open. WebKit's own reload gives up when
        // the process ends twice in a short while.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.alpha = 0
            lost = true
            guard UIApplication.shared.applicationState == .active, reloads < 3 else { return }
            reloads += 1
            load()
        }

        @objc private func appBecameActive() {
            reloads = 0
            if lost { load() }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            if let pending {
                self.pending = nil
                update(pending)
            } else if var payload = rendered {
                // Back to where you were, not to the highlight it opened at.
                // The page opens anything past 0.98 at the top, so stop short.
                if let progress { payload.state.readProgress = min(progress, 0.979) }
                let reveal = payload.reveal
                payload.reveal = nil
                render(payload)
                rendered?.reveal = reveal
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            // The reader page itself loads from the bundle; every link leaves it.
            if action.request.url?.isFileURL == true {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, let url = action.request.url {
                ExternalOpener.openWeb(url)
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "progress":
                if let value = (body["value"] as? NSNumber)?.doubleValue {
                    progress = value
                    onEvent(.progress(value))
                }
            case "finished":
                onEvent(.finished)
            case "highlight":
                guard let quote = body["quote"] as? String else { return }
                onEvent(.highlight(quote: quote, prefix: body["prefix"] as? String ?? "", suffix: body["suffix"] as? String ?? ""))
            case "direction":
                if let up = body["up"] as? Bool { onEvent(.scrolled(up: up)) }
            case "tapHighlight":
                if let id = body["id"] as? String { onEvent(.tapHighlight(id)) }
            case "tap":
                onEvent(.tap)
            default:
                break
            }
        }
    }
}

/// Serves a downloaded article's images to the reader page, which asks for
/// elephant-download://image?id=<item>&url=<address> (see reader.ts).
private final class DownloadedImages: NSObject, WKURLSchemeHandler {
    static let scheme = "elephant-download"

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = query.first(where: { $0.name == "id" })?.value,
              let address = query.first(where: { $0.name == "url" })?.value,
              let image = DownloadStore.shared.image(id, url: address) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: image.type, expectedContentLength: image.data.count, textEncodingName: nil))
        task.didReceive(image.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Adds Highlight to the text selection menu.
final class HighlightingWebView: WKWebView {
    /// The window's insets only (status bar, home indicator), never the
    /// navigation bar's. Otherwise hiding or showing the bar changes the
    /// page's env(safe-area-inset-top), which re-pads and reflows the whole
    /// article mid-scroll and makes it jump.
    override var safeAreaInsets: UIEdgeInsets {
        window?.safeAreaInsets ?? super.safeAreaInsets
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        safeAreaInsetsDidChange()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.evaluateJavaScript("window.elephant.highlightSelection()", completionHandler: nil)
        }
        builder.insertSibling(UIMenu(options: .displayInline, children: [highlight]), beforeMenu: .standardEdit)
        super.buildMenu(with: builder)
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
@MainActor
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Starts WebKit's page process and loads the reader page once at launch,
/// so the first article you open doesn't wait a second or two for it.
@MainActor
enum ReaderWarmup {
    private static var view: WKWebView?

    static func start() {
        guard view == nil, let page = Bundle.main.url(forResource: "reader", withExtension: "html", subdirectory: "Reader") else { return }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        view = webView
    }
}
