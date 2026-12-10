import ServerKit
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var signingIn = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 6) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(Color.imbueAccent)
                        Text("imbue").font(.largeTitle.bold())
                        Text("Sign in to your Jellyfin server").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .listRowBackground(Color.clear)
                Section {
                    TextField("Server", text: $server, prompt: Text("jellyfin.local:8096"))
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                } footer: {
                    Text("The address you'd type into a browser to reach Jellyfin.")
                }
                Section {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task { await signIn() }
                    } label: {
                        HStack {
                            Spacer()
                            if signingIn { ProgressView().tint(.black) } else { Text("Sign In").bold() }
                            Spacer()
                        }
                        .foregroundStyle(.black)
                    }
                    .disabled(server.isEmpty || username.isEmpty || signingIn)
                }
                .listRowBackground(Color.imbueAccent.opacity(server.isEmpty || username.isEmpty ? 0.4 : 1))
            }
            .onSubmit { Task { await signIn() } }
            .frame(maxWidth: Metrics.formWidth)
            .frame(maxWidth: .infinity)
            .imbueScreen()
        }
    }

    private func signIn() async {
        guard !server.isEmpty, !username.isEmpty, !signingIn else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            try await model.signIn(server: server, username: username, password: password)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
