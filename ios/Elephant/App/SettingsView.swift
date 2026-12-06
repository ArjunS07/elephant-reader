import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    private var palette: Palette { library.palette }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    ReaderAppearanceSheet()
                        .listRowInsets(EdgeInsets())
                }
                .paletteRows(palette)
                Section {
                    LabeledContent("Server", value: AccountStore.server.host() ?? AccountStore.server.absoluteString)
                    Button("Sign Out") {
                        library.signOut()
                        dismiss()
                    }
                    .foregroundStyle(palette.danger)
                } header: {
                    Text("Account")
                } footer: {
                    Text("Theme, font and size are shared with the web app. In an article, Aa changes them too.")
                }
                .paletteRows(palette)
                Section {
                    Text("In Safari or any app, tap Share, then elephant. Choose Read Later or Read Now.")
                    Text("In Shortcuts, use the Save to elephant action, for example on the Action button or Back Tap.")
                } header: {
                    Text("Sending pages")
                }
                .paletteRows(palette)
                .font(.footnote)
                .foregroundStyle(palette.secondary)
            }
            .foregroundStyle(palette.fg)
            .scrollContentBackground(.hidden)
            .background(palette.bg)
            .toolbarBackground(palette.bg, for: .navigationBar)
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

private extension View {
    /// Grouped rows default to white. Use the palette's raised surface so the
    /// sheet stays in the same warm, light or dark family.
    func paletteRows(_ palette: Palette) -> some View {
        listRowBackground(palette.raised)
            .listRowSeparatorTint(palette.border)
    }
}
