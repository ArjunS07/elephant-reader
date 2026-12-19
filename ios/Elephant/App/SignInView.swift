import SwiftUI

/// The first-run screen: the server and its API token, like the Chrome
/// extension's settings page.
struct SignInView: View {
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @State private var server = AccountStore.server.absoluteString
    @State private var token = ""
    @State private var error: String?
    @State private var working = false
    @FocusState private var focus: Field?

    private enum Field { case server, token }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            HStack(spacing: 8) {
                Image("ElephantMark")
                    .resizable()
                    .frame(width: 30, height: 30)
                Text("elephant")
                    .font(Typography.display(28))
            }
            .foregroundStyle(palette.accent)

            VStack(alignment: .leading, spacing: 18) {
                field("Server", text: $server, field: .server)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                field("API token", text: $token, field: .token, secure: true)
                    .textContentType(.password)
            }

            Text(error ?? " ")
                .font(.footnote)
                .foregroundStyle(palette.danger)

            Button {
                Task { await submit() }
            } label: {
                Text(working ? "Connecting…" : "Connect")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 6))
            .disabled(working || token.isEmpty)

            Text("Use the server's ELEPHANT_API_TOKEN. It is kept in the Keychain on this device.")
                .font(.footnote)
                .foregroundStyle(palette.muted)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bg)
        .onSubmit {
            if focus == .server { focus = .token } else { Task { await submit() } }
        }
    }

    private func field(_ label: String, text: Binding<String>, field: Field, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.muted)
            Group {
                if secure { SecureField("", text: text) } else { TextField("", text: text) }
            }
            .focused($focus, equals: field)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(palette.fg)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(focus == field ? palette.fg : palette.border)
                    .frame(height: 1)
            }
        }
    }

    private func submit() async {
        guard let url = AccountStore.normalize(server) else {
            error = "Enter an http or https server URL."
            return
        }
        working = true
        defer { working = false }
        do {
            try await library.signIn(server: url, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            self.error = error.localizedDescription
        }
    }
}
