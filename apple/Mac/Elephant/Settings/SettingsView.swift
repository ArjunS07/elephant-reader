import AppKit
import ElephantKit
import SwiftUI

/// elephant > Settings (⌘,): reading appearance and the account.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Reading", systemImage: "textformat") {
                AppearancePanel()
                    .padding(20)
                    .frame(width: 380)
            }
            Tab("Downloads", systemImage: "arrow.down.circle") {
                DownloadSettings()
                    .frame(width: 420)
            }
            Tab("Account", systemImage: "person.crop.circle") {
                AccountSettings()
                    .frame(width: 420)
            }
        }
        .scenePadding()
    }
}

private struct DownloadSettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        @Bindable var downloads = library.downloads
        Form {
            Toggle("Everything in Later", isOn: $downloads.everything)
        }
        .formStyle(.grouped)
    }
}

private struct AccountSettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            LabeledContent("Server", value: AccountStore.server.host() ?? AccountStore.server.absoluteString)
            LabeledContent("Status", value: library.signedIn ? "Signed in" : "Signed out")
            if library.signedIn {
                Button("Sign Out", role: .destructive) { library.signOut() }
            }
        }
        .formStyle(.grouped)
    }
}

/// Server and API token, the same pair the Chrome extension and the iOS
/// app take.
struct SignInView: View {
    @Environment(Library.self) private var library
    @State private var server = AccountStore.server.absoluteString
    @State private var token = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 22) {
            Image("ElephantMark")
                .resizable()
                .frame(width: 72, height: 72)
                .foregroundStyle(.tint)
            Text("elephant")
                .font(Typography.display(30, weight: .bold))
            VStack(spacing: 10) {
                TextField("Server", text: $server)
                SecureField("API token", text: $token)
                    .onSubmit(signIn)
            }
            .textFieldStyle(.roundedBorder)
            .frame(width: 300)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            Button(action: signIn) {
                if working { ProgressView().controlSize(.small) } else { Text("Sign In") }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(working || token.isEmpty || AccountStore.normalize(server) == nil)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func signIn() {
        guard let url = AccountStore.normalize(server), !token.isEmpty else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do { try await library.signIn(server: url, token: token) } catch { self.error = error.localizedDescription }
        }
    }
}

/// File > Save Link (⇧⌘L): a URL, prefilled from the clipboard.
struct SaveLinkView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var url = ""
    @State private var saving = false

    var body: some View {
        HStack(spacing: 10) {
            TextField("URL", text: $url)
                .textFieldStyle(.roundedBorder)
                .frame(width: 360)
                .onSubmit { save(.later) }
            if saving {
                ProgressView().controlSize(.small)
            } else {
                Button("Read Now") { save(.read) }
                    .disabled(link == nil)
                Button("Later") { save(.later) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(link == nil)
            }
        }
        .padding(16)
        .onAppear {
            if let text = NSPasteboard.general.string(forType: .string), let found = LinkParser.firstURL(in: text) {
                url = found.absoluteString
            }
        }
    }

    private var link: URL? { LinkParser.firstURL(in: url) }

    private func save(_ mode: SaveMode) {
        guard let link else { return }
        saving = true
        Task {
            let item = await library.saveLink(link, mode: mode)
            saving = false
            if mode == .read, let item { openWindow(id: "reader", value: item.id) }
            dismissWindow(id: "save-link")
        }
    }
}
