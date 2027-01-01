import Combine
import ElephantKit
import SwiftUI

/// Whatever remembers where each list was: the router on iOS, a window's
/// navigator on the Mac. It outlives the lists' views.
@MainActor
public protocol PlaceKeeper: AnyObject {
    func anchor(for list: String) -> ScrollAnchor?
    /// nil when the list is at its top.
    func remember(_ anchor: ScrollAnchor?, for list: String)
}

extension View {
    /// Opens a List where it was last left, and holds it there when a refresh
    /// adds rows above. The list's rows need `scrollMark(_:)`.
    /// - Parameters:
    ///   - list: Names the list whose rows are showing; nil while there are
    ///     none, or for one not worth remembering (search results).
    ///   - revision: Changes each time the rows are loaded.
    public func keepsPlace(in list: String?, revision: Int = 0, ids: [String], keeper: some PlaceKeeper) -> some View {
        modifier(KeepsPlace(list: list, revision: revision, ids: ids, places: keeper))
    }

    /// Lets the enclosing `keepsPlace` list find this row.
    public func scrollMark(_ id: String) -> some View {
        background { ScrollMark(id: id) }
    }
}

private struct KeepsPlace<Places: PlaceKeeper>: ViewModifier {
    let list: String?
    let revision: Int
    let ids: [String]
    let places: Places
    @State private var tracker = ScrollTracker()
    /// The list whose place has been put back, and the rows it was for.
    @State private var settled: Trigger?

    private struct Trigger: Hashable {
        var list: String?
        var revision: Int
        var empty: Bool
    }

    private var trigger: Trigger { Trigger(list: list, revision: revision, empty: ids.isEmpty) }

    private var target: ScrollAnchor.Row? {
        list.flatMap { places.anchor(for: $0)?.row(in: ids) }
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.scrollTracker, tracker)
                // For the frame or two before its place is put back, so the
                // top of the list doesn't flash first.
                .opacity(list != settled?.list && target != nil ? 0 : 1)
                .task(id: trigger) { await putBack(proxy) }
                // Covered by an article, the list still moves as the bars
                // change; that isn't anyone scrolling.
                .onDisappear { tracker.record = nil }
        }
    }

    private func putBack(_ proxy: ScrollViewProxy) async {
        guard let list, !ids.isEmpty else {
            tracker.record = nil
            return
        }
        let trigger = trigger
        let places = places
        defer {
            if !Task.isCancelled {
                settled = trigger
                tracker.record = { [weak places] in places?.remember($0, for: list) }
            }
        }
        // Back on screen as it was, or rows arriving under a moving finger:
        // leave the list alone.
        if settled == trigger || (settled?.list == list && tracker.isMoving) { return }
        // Nothing is recorded until the list is back in place, or its top
        // would overwrite where it was.
        tracker.record = nil
        if let target {
            if !tracker.isAligned(target) {
                proxy.scrollTo(target.id, anchor: .top)
                // Rows get their real heights as they appear, which moves
                // the ones below them, so settle over a few frames.
                var steady = 0
                for _ in 0..<15 where steady < 2 {
                    try? await Task.sleep(for: .milliseconds(16))
                    if Task.isCancelled { return }
                    steady = tracker.align(target) ? steady + 1 : 0
                }
            }
        } else if settled != nil, settled?.list != list {
            // Another list in the same view starts at its own top.
            tracker.scrollToTop()
        }
    }
}

extension EnvironmentValues {
    @Entry fileprivate var scrollTracker: ScrollTracker?
}

/// An invisible view behind a row that says where the row is. Lists only
/// build the rows on screen, so there are never many.
private struct ScrollMark: View {
    let id: String
    @Environment(\.scrollTracker) private var tracker

    var body: some View {
        if let tracker { MarkHost(id: id, tracker: tracker).accessibilityHidden(true) }
    }
}

#if canImport(UIKit)
private typealias NativeView = UIView
private typealias NativeScrollView = UIScrollView

private struct MarkHost: UIViewRepresentable {
    let id: String
    let tracker: ScrollTracker
    func makeUIView(context: Context) -> MarkView { MarkView() }
    func updateUIView(_ view: MarkView, context: Context) { view.set(id, tracker) }
}
#else
private typealias NativeView = NSView
private typealias NativeScrollView = NSScrollView

private struct MarkHost: NSViewRepresentable {
    let id: String
    let tracker: ScrollTracker
    func makeNSView(context: Context) -> MarkView { MarkView() }
    func updateNSView(_ view: MarkView, context: Context) { view.set(id, tracker) }
}
#endif

private final class MarkView: NativeView {
    private(set) var rowID = ""
    private weak var tracker: ScrollTracker?

    func set(_ id: String, _ tracker: ScrollTracker) {
        rowID = id
        self.tracker = tracker
        attach()
    }

    private func attach() {
        if window != nil { tracker?.attach(self) }
    }

    #if canImport(UIKit)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("not in a nib") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }

    var scrollView: NativeScrollView? {
        sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first
    }

    /// False for a row waiting to be reused.
    var isShown: Bool {
        window != nil && !sequence(first: self as UIView, next: \.superview).contains { $0.isHidden }
    }
    #else
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attach()
    }

    var scrollView: NativeScrollView? { enclosingScrollView }
    var isShown: Bool { window != nil && !isHiddenOrHasHiddenAncestor }
    #endif
}

/// Reads and sets a List's position by its rows, which SwiftUI can't do for
/// a List. Looks at them a few times a second while it moves, not per frame.
@MainActor
private final class ScrollTracker {
    /// Takes the list's place as it moves; nil while it's being put back.
    var record: ((ScrollAnchor?) -> Void)?
    private let marks = NSHashTable<MarkView>.weakObjects()
    private weak var scroll: NativeScrollView?
    private var moves: AnyCancellable?
    private var waiting = false
    private var movedAt = Date.distantPast

    /// Someone is scrolling, as opposed to the list being put back.
    var isMoving: Bool { Date.now.timeIntervalSince(movedAt) < 0.3 }

    func attach(_ mark: MarkView) {
        marks.add(mark)
        guard let found = mark.scrollView, found !== scroll else { return }
        scroll = found
        #if canImport(UIKit)
        moves = found.publisher(for: \.contentOffset).dropFirst()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.moved() } }
        #else
        found.contentView.postsBoundsChangedNotifications = true
        moves = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: found.contentView)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.moved() } }
        #endif
    }

    private func moved() {
        guard record != nil else { return }
        movedAt = .now
        guard !waiting else { return }
        waiting = true
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            waiting = false
            capture()
        }
    }

    private func capture() {
        guard let record, let scroll, scroll.window != nil else { return }
        if top + inset <= 1 { return record(nil) }
        // The rows showing below any bars.
        let rows = frames().filter { $0.frame.maxY > top + inset + 1 && $0.frame.minY < top + height }
            .map { ScrollAnchor.Row(id: $0.id, top: Double($0.frame.minY - top)) }
        if !rows.isEmpty { record(ScrollAnchor(rows: rows)) }
    }

    /// How far a row is from where it was.
    private func distance(_ row: ScrollAnchor.Row) -> CGFloat? {
        frames().first { $0.id == row.id }.map { $0.frame.minY - top - CGFloat(row.top) }
    }

    func isAligned(_ row: ScrollAnchor.Row) -> Bool {
        distance(row).map { abs($0) < 1 } ?? false
    }

    /// Moves the list so the row is where it was. True once it is, or the
    /// list can't go further.
    func align(_ row: ScrollAnchor.Row) -> Bool {
        guard let distance = distance(row) else { return false }
        let before = top
        if abs(distance) >= 1 { move(to: before + distance) }
        return abs(top - before) < 1
    }

    func scrollToTop() { move(to: -inset) }

    private func frames() -> [(id: String, frame: CGRect)] {
        guard let content else { return [] }
        return marks.allObjects.filter { $0.isShown && $0.scrollView === scroll }
            .map { ($0.rowID, $0.convert($0.bounds, to: content)) }
    }

    // MARK: Geometry, in the content's coordinates

    #if canImport(UIKit)
    private var content: UIView? { scroll }
    private var top: CGFloat { scroll.map { $0.contentOffset.y } ?? 0 }
    private var inset: CGFloat { scroll?.adjustedContentInset.top ?? 0 }
    private var height: CGFloat { scroll.map { $0.bounds.height - $0.adjustedContentInset.bottom } ?? 0 }

    private func move(to y: CGFloat) {
        guard let scroll else { return }
        let end = max(-inset, scroll.contentSize.height - height)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(max(-inset, y), end)), animated: false)
    }
    #else
    private var content: NSView? { scroll?.documentView }
    private var top: CGFloat { scroll.map { $0.contentView.bounds.minY } ?? 0 }
    private var inset: CGFloat { scroll?.contentInsets.top ?? 0 }
    private var height: CGFloat { scroll.map { $0.contentView.bounds.height - $0.contentInsets.bottom } ?? 0 }

    private func move(to y: CGFloat) {
        guard let scroll, let content else { return }
        let end = max(-inset, content.frame.height - height)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(-inset, y), end)))
        scroll.reflectScrolledClipView(clip)
    }
    #endif
}
