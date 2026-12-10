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
                        ImbueMark().padding(.bottom, 8)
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
                        error = nil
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
                        .foregroundStyle(canSubmit ? Color.imbueInk : .secondary)
                    }
                    .disabled(!canSubmit)
                }
                .listRowBackground(canSubmit ? Color.imbueCream : Color.imbueFill)
            }
            #if os(iOS)
            .scrollContentBackground(.hidden)
            #endif
            .onSubmit { Task { server == nil ? await connect() : await signIn() } }
            .onChange(of: [address, username, password]) { error = nil }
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

    /// A failed attempt stays disabled until the viewer changes what they typed.
    private var canSubmit: Bool {
        !busy && error == nil && (server == nil ? !address.isEmpty : !username.isEmpty)
    }

    /// Checks the address really is a Jellyfin server (trying its usual ports) before asking for credentials.
    private func connect() async {
        guard canSubmit, server == nil else { return }
        busy = true
        defer { busy = false }
        do {
            let found = try await ServerDiscovery.find(address, device: AppModel.device)
            withAnimation { server = found; error = nil }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func signIn() async {
        guard canSubmit, let server else { return }
        busy = true
        defer { busy = false }
        do {
            try await model.signIn(to: server, username: username, password: password)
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
                    Text(title).foregroundStyle(.white)
                    Text(detail).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
        }
    }
}
