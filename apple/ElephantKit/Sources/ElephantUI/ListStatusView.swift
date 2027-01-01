import ElephantKit
import SwiftUI

/// What a list shows in place of rows, the same in every list: nothing and
/// then a spinner while it loads, a retry when it failed, and its own symbol,
/// faint, once the server has said there is nothing in it.
public struct ListStatusView: View {
    private let status: ListStatus
    private let symbol: String
    private let color: Color
    private let retry: () -> Void

    public init(_ status: ListStatus, symbol: String, color: Color = .secondary, retry: @escaping () -> Void) {
        self.status = status
        self.symbol = symbol
        self.color = color
        self.retry = retry
    }

    public var body: some View {
        switch status {
        case .rows:
            EmptyView()
        case .loading:
            LoadingView()
        case .failed(let message):
            Button(action: retry) {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise").font(.title2)
                    Text(message).font(.subheadline).multilineTextAlignment(.center)
                }
                .foregroundStyle(color)
                .padding(24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Retry")
        case .empty:
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(color.opacity(0.45))
                .accessibilityLabel("Empty")
                .allowsHitTesting(false)
        }
    }
}

/// A spinner for waits long enough to notice. One that appears for a tenth
/// of a second is only a flicker.
public struct LoadingView: View {
    @State private var shown = false

    public init() {}

    public var body: some View {
        ProgressView()
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(.easeIn(duration: 0.2)) { shown = true }
            }
    }
}
