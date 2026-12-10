import ServerKit
import SwiftUI

struct LoginView: View {
    @Environment(AppModel.self) private var model
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var signingIn = false
    @State private var found: [DiscoveredServer] = []
    @State private var scanning = false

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
                    Text("Enter the address of your server")
                }
                ServerSuggestions(found: found, recent: model.recentServers, scanning: scanning, selection: $server)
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
            .task {
                scanning = true
                for await server in ServerDiscovery.scan(device: AppModel.device) { found.append(server) }
                scanning = false
            }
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

/// Servers to pick instead of typing: ones found on this network, and ones signed in to before.
private struct ServerSuggestions: View {
    let found: [DiscoveredServer]
    let recent: [String]
    let scanning: Bool
    @Binding var selection: String

    var body: some View {
        let recentOnly = recent.filter { address in !found.contains { $0.address.absoluteString == address } }
        if scanning || !found.isEmpty || !recentOnly.isEmpty {
            Section {
                ForEach(found) { server in
                    row(server.info.serverName, detail: "\(server.address.host() ?? "") · Jellyfin \(server.info.version)",
                        address: server.address.absoluteString, symbol: "wifi")
                }
                ForEach(recentOnly, id: \.self) { address in
                    row(URL(string: address)?.host() ?? address, detail: address, address: address, symbol: "clock.arrow.circlepath")
                }
            } header: {
                HStack {
                    Text("Servers")
                    if scanning { ProgressView().controlSize(.mini) }
                }
            }
        }
    }

    private func row(_ title: String, detail: String, address: String, symbol: String) -> some View {
        Button { selection = address } label: {
            HStack {
                Image(systemName: symbol).foregroundStyle(Color.imbueAccent).frame(width: 24)
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selection == address { Image(systemName: "checkmark").foregroundStyle(Color.imbueAccent) }
            }
        }
    }
}
