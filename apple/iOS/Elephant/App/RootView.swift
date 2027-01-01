import ElephantKit
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Lists.self) private var lists
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var router = router
        let palette = library.palette
        Group {
            if library.signedIn {
                Group {
                    // iPad, in portrait or landscape: list and reader side by
                    // side. iPhone, Slide Over and narrow Split View: tabs.
                    if sizeClass == .regular {
                        SplitRoot()
                    } else {
                        TabRoot()
                    }
                }
                .onAppear { router.setSplit(sizeClass == .regular) }
                .onChange(of: sizeClass) { _, next in router.setSplit(next == .regular) }
                .sheet(isPresented: $router.showSettings) {
                    SettingsView()
                }
                .task {
                    await library.refreshPreferences()
                    if let client = library.client { await ResponseCache.fill(from: client) }
                }
                // Reopened on an article: its list is under it and not on
                // screen to load itself, but Next Article needs it.
                .task { if router.current != nil { await lists.load(router.tab) } }
            } else {
                SignInView()
            }
        }
        .environment(\.palette, palette)
        .tint(palette.accent)
        .preferredColorScheme(palette.scheme)
        .onAppear { Chrome.apply(palette) }
        .onChange(of: palette) { _, next in Chrome.apply(next) }
        .onChange(of: library.signedIn) { _, signedIn in
            if !signedIn { lists.reset() }
        }
        // The Auto theme follows dark mode, which changes while the app is
        // in the background or behind Control Center.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            library.systemDark = Palette.systemIsDark
        }
        .overlay(alignment: .bottom) { ErrorToast() }
        .overlay(alignment: .bottom) { TrashUndoBar() }
    }
}

/// The iPhone layout: a tab per list, each pushing the reader.
private struct TabRoot: View {
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var router = router
        TabView(selection: Binding(get: { router.tab }, set: { router.select($0) })) {
            // .tabItem/.tag rather than Tab, so this runs on iOS 17.
            NavigationStack(path: $router.feedPath) {
                FeedView().readerDestination().paletteBars(palette)
            }
            .tabItem { Label("Feed", systemImage: "newspaper") }
            .tag(AppTab.feed)
            NavigationStack(path: $router.laterPath) {
                LaterView().readerDestination().paletteBars(palette)
            }
            .tabItem { Label("Later", systemImage: "bookmark") }
            .tag(AppTab.later)
            NavigationStack(path: $router.readPath) {
                ReadView().readerDestination().paletteBars(palette)
            }
            .tabItem { Label("Read", systemImage: "checkmark.circle") }
            .tag(AppTab.read)
            NavigationStack {
                SourcesView().paletteBars(palette)
            }
            .tabItem { Label("Sources", systemImage: "dot.radiowaves.up.forward") }
            .tag(AppTab.sources)
        }
        .background { ReaderShortcuts() }
    }
}

/// The iPad layout, like Mail: Feed, Later and Read in a sidebar, the list,
/// and the reader. In landscape the list stays beside the reader; in
/// portrait the reader gets the whole width and the list slides over it
/// from the leading edge, closing again when you open something.
private struct SplitRoot: View {
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette
    /// The window's width, so the list can take a third of it.
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var router = router
        NavigationSplitView(columnVisibility: $router.columns) {
            Sidebar()
                .paletteBars(palette)
        } content: {
            Group {
                switch router.tab {
                case .feed: FeedView()
                case .later: LaterView()
                case .read: ReadView()
                case .sources: SourcesView()
                }
            }
            .paletteBars(palette)
            .navigationSplitViewColumnWidth(max(300, (width / 3).rounded()))
        } detail: {
            NavigationStack {
                if let route = router.selection {
                    ReaderScreen(route: route)
                        // A fresh reader per item, so nothing carries over.
                        .id(route.id)
                } else {
                    // Nothing open: a blank page. The list beside it says
                    // what to do.
                    palette.bg.ignoresSafeArea()
                }
            }
            .paletteBars(palette)
        }
        .navigationSplitViewStyle(.balanced)
        .background { SectionShortcuts() }
        .background { ReaderShortcuts() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            width = size.width
            // In portrait the sidebar slides over the list rather than
            // sitting beside it.
            router.sidebarOverlays = size.height > size.width
        }
    }
}

/// j and k step to the next and previous article of the list, like the web
/// reader, wherever focus is (including inside the article).
struct ReaderShortcuts: View {
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            Button("Next Article") { router.step(1) }.keyboardShortcut("j", modifiers: [])
            Button("Previous Article") { router.step(-1) }.keyboardShortcut("k", modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Feed, Later and Read.
private struct Sidebar: View {
    @Environment(Router.self) private var router
    @Environment(\.palette) private var palette

    private let sections: [(AppTab, String, String)] = [
        (.feed, "Feed", "newspaper"),
        (.later, "Later", "bookmark"),
        (.read, "Read", "checkmark.circle"),
        (.sources, "Sources", "dot.radiowaves.up.forward"),
    ]

    var body: some View {
        List {
            ForEach(sections, id: \.0) { tab, title, image in
                let on = router.tab == tab
                Button { router.select(tab) } label: {
                    Label(title, systemImage: image)
                        .foregroundStyle(on ? palette.accent : palette.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(on ? palette.accentSoft : palette.surface)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(palette.surface)
        .navigationTitle("elephant")
    }
}

/// ⌘1–3 for Feed, Later and Read, wherever focus is. Invisible buttons, so
/// they work while the sidebar is hidden too.
private struct SectionShortcuts: View {
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            Button("Feed") { router.tab = .feed }.keyboardShortcut("1", modifiers: .command)
            Button("Later") { router.tab = .later }.keyboardShortcut("2", modifiers: .command)
            Button("Read") { router.tab = .read }.keyboardShortcut("3", modifiers: .command)
            Button("Sources") { router.tab = .sources }.keyboardShortcut("4", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// "Moved to Trash" with Undo, after trashing an item. Fades after a few
/// seconds.
private struct TrashUndoBar: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    var body: some View {
        if let notice = library.lastTrashed {
            HStack(spacing: 12) {
                Text("Moved to Trash")
                    .font(.footnote)
                    .foregroundStyle(palette.fg)
                    .lineLimit(1)
                Button("Undo") {
                    withAnimation { library.restore(notice.id, from: notice.fallback) }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.raised, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.border))
            .padding(.bottom, 64)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Moved \(notice.title) to Trash")
            .accessibilityAction(named: "Undo") { library.restore(notice.id, from: notice.fallback) }
            .task(id: notice.id) {
                try? await Task.sleep(for: .seconds(6))
                withAnimation { if library.lastTrashed == notice { library.lastTrashed = nil } }
            }
        }
    }
}

/// A one-line error that fades after a few seconds.
private struct ErrorToast: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    var body: some View {
        if let message = library.lastError {
            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.fg)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.border))
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { library.lastError = nil }
                }
        }
    }
}

extension View {
    func readerDestination() -> some View {
        navigationDestination(for: ReaderRoute.self) { route in
            ReaderScreen(route: route)
                // A link can replace the article a launch reopened.
                .id(route.id)
                .background { TabBarHidden().frame(width: 0, height: 0) }
        }
    }
}
