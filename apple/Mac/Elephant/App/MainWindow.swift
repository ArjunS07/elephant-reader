import ElephantKit
import SwiftUI

/// A main window: sidebar, list, and reader, like Mail. Each window has its
/// own navigation.
struct MainWindow: View {
    @Environment(Library.self) private var library
    @State private var navigator = Navigator(library: Library.shared)
    @State private var columns: NavigationSplitViewVisibility = .all
    /// Where this window was, when macOS reopens it.
    @SceneStorage("place") private var storedPlace: Data?
    /// A link opened this window, and chose where it is.
    @State private var opened = false
    /// Where the last used window was, for the first one of a launch: macOS
    /// by default closes windows when you quit, and their storage with them.
    private static let lastPlace = "place"
    private static var launched = false

    var body: some View {
        Group {
            if library.signedIn {
                splitView
            } else {
                SignInView()
                    .frame(minWidth: 520, minHeight: 440)
            }
        }
        .environment(\.palette, library.palette)
        .preferredColorScheme(library.palette.colorScheme)
        .containerBackground(Color(nsColor: library.palette.bg), for: .window)
        .overlay(alignment: .bottom) { ErrorBanner() }
        .onOpenURL(perform: open)
    }

    private var splitView: some View {
        @Bindable var navigator = navigator
        return NavigationSplitView(columnVisibility: $columns) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } content: {
            Group {
                if navigator.sidebar == .sources {
                    SourcesView()
                } else if navigator.sidebar == .highlights {
                    HighlightsColumn()
                } else {
                    ItemListColumn()
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 380, max: 560)
        } detail: {
            DetailColumn()
        }
        .navigationSplitViewStyle(.balanced)
        // The titlebar's own backdrop is opaque white; it shows wherever
        // content doesn't scroll under the toolbar (the Sources table).
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .environment(navigator)
        .focusedSceneValue(\.navigator, navigator)
        .navigationTitle(navigator.title)
        .navigationSubtitle(navigator.subtitle)
        .task { await library.refreshAccount() }
        .task(id: library.refreshGeneration) { await navigator.load() }
        .onChange(of: library.highlightRevision) {
            if navigator.sidebar == .highlights { Task { await navigator.load() } }
        }
        .onChange(of: navigator.focusMode) { _, focus in
            withAnimation { columns = focus ? .detailOnly : .all }
        }
        .onChange(of: columns) { _, visibility in
            if visibility != .detailOnly, navigator.focusMode { navigator.focusMode = false }
        }
        .onChange(of: navigator.place) { navigator.setNeedsSave() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in navigator.saveNow() }
        // After the sidebar table's first layout, not during it.
        .onAppear { DispatchQueue.main.async { restore() } }
    }

    private func restore() {
        guard navigator.save == nil else { return }
        let last = Self.launched ? nil : UserDefaults.standard.data(forKey: Self.lastPlace)
        Self.launched = true
        if let saved = (storedPlace ?? last).flatMap({ try? JSONDecoder().decode(SavedPlace.self, from: $0) }) {
            navigator.restore(saved, staying: opened)
        }
        navigator.save = { saved in
            guard let data = try? JSONEncoder().encode(saved) else { return }
            storedPlace = data
            UserDefaults.standard.set(data, forKey: Self.lastPlace)
        }
    }

    /// elephant://item/<id>, elephant://later, elephant://read: the same
    /// links the iOS app opens.
    private func open(_ url: URL) {
        guard url.scheme == "elephant" else { return }
        opened = true
        switch url.host() {
        case "item":
            let id = url.pathComponents.dropFirst().first ?? ""
            if !id.isEmpty {
                navigator.sidebar = .later
                navigator.select(id: id)
            }
        case "later": navigator.sidebar = .later
        case "read": navigator.sidebar = .read
        case "highlights": navigator.sidebar = .highlights
        case "feed": navigator.sidebar = .inbox
        default: break
        }
    }
}

/// The reader for the selected row, or a placeholder.
private struct DetailColumn: View {
    @Environment(Navigator.self) private var navigator

    var body: some View {
        if navigator.sidebar == .sources {
            SourceDetail()
        } else if let row = navigator.selectedRow {
            ReaderView(row: row, navigator: navigator, reveal: navigator.selectedHighlight?.id)
                .id(row.id)
        } else if navigator.selection.count > 1 {
            Text("\(navigator.selection.count)")
                .font(Typography.display(40, weight: .regular))
                .foregroundStyle(.quaternary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }
}

/// A short-lived message for a failed request, over the bottom of the window.
struct ErrorBanner: View {
    @Environment(Library.self) private var library

    var body: some View {
        if let message = library.lastError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(message).lineLimit(2)
                Button {
                    library.lastError = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: message) {
                try? await Task.sleep(for: .seconds(6))
                if library.lastError == message {
                    withAnimation { library.lastError = nil }
                }
            }
        }
    }
}

/// A failed load: one retry button; the reason is in its tooltip.
struct RetryView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            Label("Retry", systemImage: "arrow.clockwise")
        }
        .help(message)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
