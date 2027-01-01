import ElephantKit
import SwiftUI

/// Settings in the web app's style: plain sections with small headings and
/// hairline rules, all on one left edge, instead of iOS's inset cards.
struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    private var palette: Palette { library.palette }
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    section("Reading") {
                        ReaderAppearanceSheet(inset: false)
                    }
                    section("Downloads") {
                        @Bindable var downloads = library.downloads
                        Toggle("Everything in Later", isOn: $downloads.everything)
                            .foregroundStyle(palette.fg)
                            .padding(.vertical, 8)
                            .padding(.trailing, 2)
                    }
                    section("Account") {
                        row {
                            Text("Server").foregroundStyle(palette.fg)
                            Spacer()
                            Text(AccountStore.server.host() ?? AccountStore.server.absoluteString)
                                .foregroundStyle(palette.secondary)
                        }
                        rule
                        Button("Sign Out") { confirmSignOut = true }
                            .foregroundStyle(palette.danger)
                            .confirmationDialog("Sign out of elephant on this device?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                                Button("Sign Out", role: .destructive) {
                                    library.signOut()
                                    router.reset()
                                    dismiss()
                                }
                            }
                        .padding(.vertical, 10)
                    }
                    section("Sending pages") {
                        Text("Share → elephant")
                            .padding(.vertical, 10)
                        rule
                        Text("Shortcuts → Save to elephant")
                            .padding(.vertical, 10)
                    }
                    .font(.footnote)
                    .foregroundStyle(palette.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .background(palette.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .environment(\.palette, library.palette)
        .tint(library.palette.accent)
        .preferredColorScheme(library.palette.scheme)
    }

    private var rule: some View {
        Rectangle().fill(palette.border).frame(height: 0.5)
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack { content() }.padding(.vertical, 10)
    }

    private func section<Content: View>(_ title: String, note: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased())
                .font(Typography.mono(11))
                .foregroundStyle(palette.muted)
                .padding(.bottom, 8)
            rule
            content()
            rule
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .padding(.top, 8)
            }
        }
    }
}
