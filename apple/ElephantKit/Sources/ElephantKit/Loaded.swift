import Foundation

/// What a list has to say when it has no rows to show.
public enum ListStatus: Hashable, Sendable {
    case rows
    case loading
    case failed(String)
    case empty

    public var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}

/// What was loaded, and the request it answers. A list asks this whether it
/// is empty instead of keeping a flag of its own: a flag outlives the request
/// it was about, and then says "empty" of a list nobody has fetched yet.
public struct Loaded<Request: Hashable, Value> {
    public private(set) var value: Value?
    /// The request the value answers.
    public private(set) var request: Request?
    /// When the value was requested from the server.
    public private(set) var asked = Date.distantPast
    /// Goes up each time a value arrives, saved or fresh.
    public private(set) var revision = 0
    /// The server answered the request, as opposed to a saved copy.
    private var confirmed = false
    private var failure: (request: Request, message: String)?

    public init() {}

    /// Whether the value answers this request.
    public func answers(_ request: Request) -> Bool { value != nil && self.request == request }

    /// What to show for a request: its own answer, or until that comes, one
    /// that stands in for it (a search's last results while you type). Once
    /// the request has failed, nothing stands in.
    public func shown(for request: Request, standIn: (Request) -> Bool = { _ in false }) -> Value? {
        if answers(request) { return value }
        guard failure?.request != request, let held = self.request, standIn(held) else { return nil }
        return value
    }

    /// Changes the value in place: an edit made here, not an answer.
    public mutating func edit(_ change: (inout Value) -> Void) {
        guard var next = value else { return }
        change(&next)
        value = next
    }

    /// A request went out: a failure before it no longer counts.
    public mutating func start(_ request: Request) {
        if failure?.request == request { failure = nil }
    }

    /// saved is true for a copy from disk, which shows but proves nothing.
    public mutating func show(_ value: Value, for request: Request, asked: Date, saved: Bool = false) {
        self.value = value
        self.request = request
        self.asked = asked
        confirmed = !saved
        failure = nil
        revision += 1
    }

    public mutating func fail(_ message: String, for request: Request) {
        failure = (request, message)
    }

    /// isEmpty is whether the list shows no rows, however they were filtered.
    /// Only an answer from the server to this very request makes it `empty`.
    public func status(for request: Request, isEmpty: Bool) -> ListStatus {
        if !isEmpty { return .rows }
        if confirmed, answers(request) { return .empty }
        if let failure, failure.request == request { return .failed(failure.message) }
        return .loading
    }
}
