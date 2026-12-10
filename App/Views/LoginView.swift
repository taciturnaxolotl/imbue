import ServerKit
import SwiftUI

/// Two steps: find a server that answers as Jellyfin, then sign in to it.
struct LoginView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var server: DiscoveredServer?
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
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
                        Text(server.map { "Sign in to \($0.info.serverName)" } ?? "Connect to your Jellyfin server")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .listRowBackground(Color.clear)

                if let server {
                    Section {
                        LabeledContent(server.info.serverName, value: server.address.host() ?? "")
                        Button("Change server") { withAnimation { self.server = nil; error = nil } }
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
                } else {
                    Section {
                        TextField("Server", text: $address, prompt: Text("jellyfin.local"))
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                    } footer: {
                        Text("Enter the address of your server")
                    }
                    ServerSuggestions(found: found, recent: model.recentServers, scanning: scanning) { picked in
                        address = picked
                        Task { await connect() }
                    }
                }

                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task { server == nil ? await connect() : await signIn() }
                    } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView().tint(Color.imbueInk) } else { Text(server == nil ? "Continue" : "Sign In").bold() }
                            Spacer()
                        }
                        .foregroundStyle(Color.imbueInk)
                    }
                    .disabled(!canSubmit)
                }
                .listRowBackground(Color.imbueCream.opacity(canSubmit ? 1 : 0.4))
            }
            .onSubmit { Task { server == nil ? await connect() : await signIn() } }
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

    private var canSubmit: Bool {
        !busy && (server == nil ? !address.isEmpty : !username.isEmpty)
    }

    /// Checks the address really is a Jellyfin server (trying its usual ports) before asking for credentials.
    private func connect() async {
        guard !address.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let found = try await JellyfinClient.findServer(address, device: AppModel.device)
            withAnimation { server = found; error = nil }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func signIn() async {
        guard let server, !username.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await model.signIn(server: server.address, username: username, password: password)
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
    let pick: (String) -> Void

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
        Button { pick(address) } label: {
            HStack {
                Image(systemName: symbol).foregroundStyle(Color.imbueAccent).frame(width: 24)
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
        }
    }
}
