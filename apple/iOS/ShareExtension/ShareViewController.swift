import ElephantKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet: Read later or Read now, like the Chrome extension's popup.
/// In Safari, Preprocess.js has already run Readability on the live page. From
/// other apps only a URL arrives, so the page is fetched and extracted here.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        model.cancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        model.openURL = { [weak self] url in self?.openInApp(url) ?? false }

        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .systemBackground
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        Task { await model.load(from: extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    /// Extensions cannot call UIApplication.open directly. Walking the
    /// responder chain to the application and calling it through the runtime
    /// is the long-standing workaround. If it stops working, the app opens the
    /// item the next time it becomes active (AccountStore.pendingOpenItem).
    private func openInApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication, application.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
                let open = unsafeBitCast(application.method(for: selector), to: Open.self)
                open(application, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading
        case ready
        case sending(SaveMode)
        case saved(SaveMode, title: String)
        case failed(String)
    }

    var phase: Phase = .loading
    var page: CapturedPage?
    var finish: () -> Void = {}
    var cancel: () -> Void = {}
    var openURL: (URL) -> Bool = { _ in false }
    private var fromSafari = false

    var signedIn: Bool { AccountStore.isConfigured }

    func load(from items: [NSExtensionItem]) async {
        let providers = items.flatMap { $0.attachments ?? [] }
        // Safari: the preprocessing results from Preprocess.js.
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            if let dict = await Self.loadItem(provider, .propertyList) as? [String: Any],
               let results = dict[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
               let captured = CapturedPage(dictionary: results) {
                page = captured
                fromSafari = true
                phase = .ready
                return
            }
        }
        // Other apps: a URL, or text that contains one.
        let title = items.compactMap { $0.attributedContentText?.string }.first
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await Self.loadItem(provider, .url) as? URL, !url.isFileURL {
                page = .link(url, title: title)
                phase = .ready
                return
            }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await Self.loadItem(provider, .plainText) as? String,
               let url = Self.firstURL(in: text) {
                page = .link(url, title: nil)
                phase = .ready
                return
            }
        }
        phase = .failed("There's no web page to send.")
    }

    func send(_ mode: SaveMode) async {
        guard var page else { return }
        phase = .sending(mode)
        do {
            if !fromSafari, let url = URL(string: page.url) {
                page = await PageSaver.capture(url, title: page.title)
            }
            let item = try await PageSaver.save(page, mode: mode)
            phase = .saved(mode, title: item.title)
            if mode == .read {
                // Left set even when the open call goes through: the call
                // can't tell whether iOS actually opened the app. The app
                // clears it once it shows the item.
                AccountStore.pendingOpenItem = item.id
                if let url = URL(string: "elephant://item/\(item.id)") { _ = openURL(url) }
                finish()
            } else {
                try? await Task.sleep(for: .seconds(0.9))
                finish()
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// NSItemProvider is not Sendable, so its async loadItem warns when called
    /// from the main actor. The completion-handler form is called here instead,
    /// with the loaded value handed back in an unchecked box.
    private struct LoadedItem: @unchecked Sendable { let value: Any? }

    private static func loadItem(_ provider: NSItemProvider, _ type: UTType) async -> Any? {
        await withCheckedContinuation { (continuation: CheckedContinuation<LoadedItem, Never>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                continuation.resume(returning: LoadedItem(value: item))
            }
        }.value
    }

    private static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, range: range)?.url.flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
    }
}

struct ShareView: View {
    let model: ShareModel
    @Environment(\.colorScheme) private var scheme

    private var palette: Palette {
        let name = AccountStore.defaults.string(forKey: "theme") ?? "warm"
        let palette = Palette.named(name, systemDark: scheme == .dark)
        // Follow the system when it is dark and the app theme is light.
        return scheme == .dark && palette.scheme == .light ? .dark : palette
    }

    var body: some View {
        ScrollView {
            card
        }
        .background(palette.bg.ignoresSafeArea())
        .preferredColorScheme(palette.scheme)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Image("ElephantMark").resizable().frame(width: 24, height: 24)
                    Text("elephant").font(Typography.display(18, relativeTo: .headline))
                }
                .foregroundStyle(palette.accent)
                Spacer()
                Button { model.cancel() } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.muted)
                        .padding(6)
                        .background(palette.surface, in: Circle())
                }
                .accessibilityLabel("Cancel")
            }

            if let page = model.page {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title)
                        .font(.system(.body, weight: .medium))
                        .foregroundStyle(palette.fg)
                        .lineLimit(3)
                    Text(Formatting.host(page.url))
                        .font(Typography.mono(11))
                        .foregroundStyle(palette.muted)
                }
            }

            status

            if !model.signedIn {
                Text("Not signed in")
                    .font(.footnote)
                    .foregroundStyle(palette.danger)
            } else {
                HStack(spacing: 10) {
                    actionButton("Read Later", systemImage: "bookmark", mode: .later, prominent: true)
                    actionButton("Read Now", systemImage: "book", mode: .read, prominent: false)
                }
            }
        }
        .padding(20)
        .environment(\.palette, palette)
        .tint(palette.accent)
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .sending(let mode):
            Label(mode == .later ? "Saving…" : "Opening…", systemImage: "arrow.up.circle")
                .font(.footnote).foregroundStyle(palette.secondary)
        case .saved(let mode, _):
            Label(mode == .later ? "Saved to Later" : "Saved", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.medium)).foregroundStyle(palette.accent)
        case .failed(let message):
            Text(message).font(.footnote).foregroundStyle(palette.danger)
        case .ready:
            EmptyView()
        }
    }

    private func actionButton(_ title: String, systemImage: String, mode: SaveMode, prominent: Bool) -> some View {
        Button {
            Task { await model.send(mode) }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(prominent ? Color.white : palette.accent)
                .background(prominent ? palette.accent : palette.accentSoft, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(model.page == nil || { if case .sending = model.phase { return true }; return false }())
    }
}
