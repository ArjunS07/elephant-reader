import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    ReaderAppearanceSheet()
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    LabeledContent("Server", value: AccountStore.server.host() ?? AccountStore.server.absoluteString)
                    Button("Sign Out", role: .destructive) {
                        library.signOut()
                        dismiss()
                    }
                } header: {
                    Text("Account")
                } footer: {
                    Text("Theme, font and size are shared with the web app. In an article, Aa changes them too.")
                }
                Section {
                    Text("In Safari or any app, tap Share, then elephant. Choose Read Later or Read Now.")
                    Text("In Shortcuts, use the Save to elephant action, for example on the Action button or Back Tap.")
                } header: {
                    Text("Sending pages")
                }
                .font(.footnote)
                .foregroundStyle(palette.secondary)
            }
            .scrollContentBackground(.hidden)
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
}
