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
    /// The "Up next" link at the end of the article.
    case next
}

/// What the reader page renders. Encoded as JSON for window.elephant.render.
struct ReaderPayload: Encodable, Equatable {
    var item: Item
    var source: Source
    var state: ItemState
    var highlights: [Highlight]
    var theme: String
    var font: String
    var fontSize: Double
    var lineHeight: Double
    /// The next article's title, for the "Up next" link at the end.
    var next: String?
}

struct UpNext: Encodable {
    var title: String?
}

struct Appearance: Encodable, Equatable {
    var theme: String
    var font: String
    var fontSize: Double
    var lineHeight: Double
}

/// The article, rendered by the web app's own Markdown and highlight code
/// (Resources/Reader, built by ios/scripts/build-reader.mjs) in a web view.
struct ReaderWebView: UIViewRepresentable {
    let payload: ReaderPayload
    let background: Color
    let onEvent: (ReaderEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEvent: onEvent) }

    func makeUIView(context: Context) -> HighlightingWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakHandler(context.coordinator), name: "elephant")
        config.dataDetectorTypes = []
        let webView = HighlightingWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(background)
        webView.scrollView.backgroundColor = UIColor(background)
        // The page pads itself for the status and navigation bars (see
        // reader-ios.css), so scroll position 0 is the top of the article
        // whether the bar is showing or not.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = true
        context.coordinator.webView = webView
        context.coordinator.pending = payload
        if let page = Bundle.main.url(forResource: "reader", withExtension: "html", subdirectory: "Reader") {
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ webView: HighlightingWebView, context: Context) {
        context.coordinator.onEvent = onEvent
        webView.backgroundColor = UIColor(background)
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

        init(onEvent: @escaping (ReaderEvent) -> Void) {
            self.onEvent = onEvent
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
            let appearance = Appearance(theme: payload.theme, font: payload.font, fontSize: payload.fontSize, lineHeight: payload.lineHeight)
            let old = Appearance(theme: rendered.theme, font: rendered.font, fontSize: rendered.fontSize, lineHeight: rendered.lineHeight)
            if appearance != old { call("applyAppearance", appearance) }
            if payload.highlights != rendered.highlights { call("setHighlights", payload.highlights) }
            if payload.next != rendered.next { call("setNext", UpNext(title: payload.next)) }
            self.rendered = payload
        }

        private func render(_ payload: ReaderPayload) {
            rendered = payload
            call("render", payload)
        }

        private func call(_ function: String, _ argument: some Encodable) {
            guard let data = try? JSONEncoder().encode(argument), let json = String(data: data, encoding: .utf8) else { return }
            webView?.evaluateJavaScript("window.elephant.\(function)(\(json))", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            if let pending { update(pending) }
            pending = nil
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
                if let value = (body["value"] as? NSNumber)?.doubleValue { onEvent(.progress(value)) }
            case "finished":
                onEvent(.finished)
            case "highlight":
                guard let quote = body["quote"] as? String else { return }
                onEvent(.highlight(quote: quote, prefix: body["prefix"] as? String ?? "", suffix: body["suffix"] as? String ?? ""))
            case "direction":
                if let up = body["up"] as? Bool { onEvent(.scrolled(up: up)) }
            case "tapHighlight":
                if let id = body["id"] as? String { onEvent(.tapHighlight(id)) }
            case "next":
                onEvent(.next)
            default:
                break
            }
        }
    }
}

/// Adds Highlight to the text selection menu.
final class HighlightingWebView: WKWebView {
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
