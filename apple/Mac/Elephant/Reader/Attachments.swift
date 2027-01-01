import AppKit
import ElephantKit
import SwiftUI

// MARK: Images

/// Loads and keeps article images in memory for the session.
@MainActor
final class ImageStore {
    static let shared = ImageStore()
    private let cache = NSCache<NSURL, NSImage>()
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        // Like the web reader's referrerpolicy=no-referrer.
        config.httpAdditionalHeaders = ["Accept": "image/avif,image/webp,image/png,image/*;q=0.8"]
        return URLSession(configuration: config)
    }()

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    /// The article's downloaded copy if it has one, else from the web.
    func image(_ url: URL, in itemID: String) async -> NSImage? {
        if let image = cached(url) { return image }
        if let task = inFlight[url] { return await task.value }
        let task = Task<NSImage?, Never> {
            let stored = await Task.detached { DownloadStore.shared.image(itemID, loading: url) }.value
            if let stored, let image = NSImage(data: stored) { return image }
            guard let (data, response) = try? await Self.session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let image = NSImage(data: data) else { return nil }
            return image
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

/// An image in the article. Its size comes from the Markdown ("size:WxH",
/// set by internal/content) so the text below doesn't jump while it loads;
/// it never grows past its own size or the column.
final class RemoteImageAttachment: NSTextAttachment {
    let itemID: String
    let url: URL
    var naturalSize: CGSize?
    let alt: String
    let placeholder: NSColor

    init(itemID: String, url: URL, size: CGSize?, alt: String, placeholder: NSColor) {
        self.itemID = itemID
        self.url = url
        self.naturalSize = size
        self.alt = alt
        self.placeholder = placeholder
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = RemoteImageViewProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }

    /// The size to draw at in a column `width` wide.
    func displaySize(width: CGFloat) -> CGSize {
        guard let size = naturalSize, size.width > 0 else { return CGSize(width: width, height: width * 0.5) }
        let scale = min(1, width / size.width)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}

final class RemoteImageViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let attachment = textAttachment as? RemoteImageAttachment else { return }
        let view = RemoteImageView(attachment: attachment) { [weak self] in self?.relayout() }
        self.view = view
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        guard let attachment = textAttachment as? RemoteImageAttachment else { return .zero }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let size = attachment.displaySize(width: max(40, proposedLineFragment.width - padding * 2))
        return CGRect(origin: .zero, size: size)
    }

    /// Once an image without a stored size loads, lay its line out again.
    @MainActor private func relayout() {
        let location = self.location
        guard let manager = textLayoutManager,
              let end = manager.location(location, offsetBy: 1),
              let range = NSTextRange(location: location, end: end) else { return }
        manager.invalidateLayout(for: range)
        manager.textViewportLayoutController.layoutViewport()
    }
}

/// Draws the placeholder, then the image; double-click opens it in the
/// browser, and it can be dragged out or copied.
final class RemoteImageView: NSView {
    private let attachment: RemoteImageAttachment
    private let onSize: @MainActor () -> Void
    private let imageView = NSImageView()
    private var task: Task<Void, Never>?

    init(attachment: RemoteImageAttachment, onSize: @escaping @MainActor () -> Void) {
        self.attachment = attachment
        self.onSize = onSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.masksToBounds = true
        layer?.backgroundColor = attachment.placeholder.cgColor
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.setAccessibilityLabel(attachment.alt.isEmpty ? "Image" : attachment.alt)
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)
        toolTip = attachment.alt.isEmpty ? nil : attachment.alt
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, task == nil, imageView.image == nil else { return }
        if let cached = ImageStore.shared.cached(attachment.url) {
            show(cached, animated: false)
            return
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await ImageStore.shared.image(attachment.url, in: attachment.itemID)
            if let image { show(image, animated: true) }
        }
    }

    @MainActor private func show(_ image: NSImage, animated: Bool) {
        imageView.frame = bounds
        imageView.image = image
        layer?.backgroundColor = NSColor.clear.cgColor
        if attachment.naturalSize == nil, let rep = image.representations.first {
            let pixels = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            attachment.naturalSize = pixels.width > 0 ? CGSize(width: pixels.width / 2, height: pixels.height / 2) : image.size
            onSize()
        }
        if animated {
            imageView.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                imageView.animator().alphaValue = 1
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { NSWorkspace.shared.open(attachment.url) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Image in Browser", action: #selector(openImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Image", action: #selector(copyImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Image Address", action: #selector(copyAddress), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openImage() { NSWorkspace.shared.open(attachment.url) }

    @objc private func copyImage() {
        guard let image = imageView.image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @objc private func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(attachment.url.absoluteString, forType: .string)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

// MARK: Tables

/// A GFM table as its own view: it scrolls sideways when wider than the
/// column, like the web reader's .table-scroll, and its text is selectable.
final class TableAttachment: NSTextAttachment {
    let rows: [[NSAttributedString]]
    let alignments: [NSTextAlignment]
    let palette: Palette
    let font: NSFont

    init(rows: [[NSAttributedString]], alignments: [NSTextAlignment], palette: Palette, font: NSFont) {
        self.rows = rows
        self.alignments = alignments
        self.palette = palette
        self.font = font
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = TableViewProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }

    /// The table's height, measured once per width.
    private var measured: (width: CGFloat, height: CGFloat)?

    @MainActor func height(width: CGFloat) -> CGFloat {
        if let measured, abs(measured.width - width) < 1 { return measured.height }
        let host = NSHostingView(rootView: TableBlock(attachment: self))
        host.frame.size.width = width
        let height = ceil(host.fittingSize.height)
        measured = (width, height)
        return height
    }
}

final class TableViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let attachment = textAttachment as? TableAttachment else { return }
        view = MainActor.assumeIsolated { NSHostingView(rootView: TableBlock(attachment: attachment)) }
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        guard let attachment = textAttachment as? TableAttachment else { return .zero }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let width = max(80, proposedLineFragment.width - padding * 2)
        let height = MainActor.assumeIsolated { attachment.height(width: width) }
        return CGRect(x: 0, y: 0, width: width, height: height)
    }
}

private struct TableBlock: View {
    let attachment: TableAttachment

    var body: some View {
        let palette = attachment.palette
        let columns = attachment.rows.map(\.count).max() ?? 0
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(attachment.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            let text = column < row.count ? row[column] : NSAttributedString()
                            Text(AttributedString(text))
                                .fontWeight(index == 0 ? .semibold : .regular)
                                .foregroundStyle(index == 0 ? Color(nsColor: palette.secondary) : Color(nsColor: palette.fg))
                                .multilineTextAlignment(alignment(column))
                                .frame(maxWidth: 360, alignment: frameAlignment(column))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)
                                .frame(maxHeight: .infinity, alignment: .top)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color(nsColor: palette.border)).frame(height: index == 0 ? 1.5 : 1)
                    }
                }
            }
            .textSelection(.enabled)
            .font(Font(attachment.font as CTFont))
            .monospacedDigit()
        }
        .scrollIndicators(.automatic)
        .environment(\.colorScheme, palette.colorScheme)
    }

    private func alignment(_ column: Int) -> TextAlignment {
        switch column < attachment.alignments.count ? attachment.alignments[column] : .left {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }

    private func frameAlignment(_ column: Int) -> Alignment {
        switch column < attachment.alignments.count ? attachment.alignments[column] : .left {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }
}
