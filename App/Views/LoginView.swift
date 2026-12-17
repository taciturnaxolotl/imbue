import ServerKit
import SwiftUI

/// Two steps: find a server that answers as Jellyfin, then sign in to it.
struct LoginView: View {
    @Environment(AppModel.self) private var model
    /// Set when adding a server from Settings, where there is somewhere to go back to.
    var cancel: (() -> Void)?
    @State private var address: String
    @State private var server: DiscoveredServer?
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    @State private var found: [DiscoveredServer] = []
    @State private var scanning = false
    /// A server to look up straight away, as one another device uses.
    private let initialAddress: String

    init(address: String = "", cancel: (() -> Void)? = nil) {
        _address = State(initialValue: address)
        initialAddress = address
        self.cancel = cancel
    }
    #if os(tvOS)
    @State private var phone = PhoneSignIn()
    #endif

    var body: some View {
        NavigationStack {
            content
                .onSubmit { Task { await submit() } }
                .onChange(of: [address, username, password]) { error = nil }
                .task {
                    if !initialAddress.isEmpty, server == nil { await connect() }
                }
                .task {
                    // Recent addresses learn which server they are, so one server under two names shows once.
                    for address in model.recentServers {
                        guard let url = URL(string: address), model.serverID(at: url) == nil,
                              let found = try? await ServerDiscovery.find(address, device: AppModel.device, timeout: 3) else { continue }
                        model.remember(found)
                    }
                }
                .task {
                    scanning = true
                    for await server in ServerDiscovery.scan(device: AppModel.device) {
                        model.remember(server)
                        found.append(server)
                    }
                    scanning = false
                }
                .toolbar {
                    if let cancel {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                    }
                }
                .imbueScreen()
        }
    }

    #if os(tvOS)
    /// No Form on tvOS: fields there are their own focus platters, so a list row around one reads as a box in a box.
    private var content: some View {
        ScrollView {
            VStack(spacing: 48) {
                header
                if let server { signInStep(server) } else { serverStep }
            }
            .padding(.vertical, 60)
            .frame(maxWidth: .infinity)
        }
    }

    private var serverStep: some View {
        VStack(spacing: 24) {
            // A resting field is darker than this page; the buttons' platter shows where it is.
            fields.background(.fill.tertiary, in: .capsule)
            if let error { Text(error).foregroundStyle(.red) }
            Button { Task { await submit() } } label: { submitLabel.frame(maxWidth: .infinity) }
                .disabled(!canSubmit)
            if let status = phone.status { Text(status).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            PhoneSignInButton { endpoint in
                Task {
                    guard let found = await phone.pair(with: endpoint) else { return }
                    withAnimation { server = found; error = nil }
                }
            }
            suggestions.padding(.top, 16)
        }
        .frame(width: Metrics.formWidth)
    }

    /// Two ways in side by side, as TV sign-in screens lay them out: a password, or a code approved elsewhere.
    private func signInStep(_ server: DiscoveredServer) -> some View {
        VStack(spacing: 48) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 24) {
                    Text("With your password").font(.headline).foregroundStyle(.secondary)
                    fields.background(.fill.tertiary, in: .capsule)
                    if let error { Text(error).foregroundStyle(.red).multilineTextAlignment(.center) }
                    Button { Task { await submit() } } label: { submitLabel.frame(maxWidth: .infinity) }
                        .disabled(!canSubmit)
                }
                .frame(width: 620)
                Rectangle().fill(.quaternary).frame(width: 1, height: 340).padding(.horizontal, 72)
                QuickConnectPanel(server: server, status: phone.status) { code in Task { await phone.offer(code: code) } }
                    .frame(width: 620)
            }
            Button("Change Server", action: changeServer)
        }
    }
    #else
    private var content: some View {
        Form {
            Section { header }
                .listRowBackground(Color.clear)

            // The server is named in the header, so the form is just the fields and fits a phone without scrolling.
            if let server {
                Section { fields } footer: { Text("At \(server.address.host() ?? server.address.absoluteString)") }
            } else {
                Section { fields } footer: { Text("Enter the address of your server") }
                suggestions
            }

            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                Button { Task { await submit() } } label: {
                    submitLabel.frame(maxWidth: .infinity)
                        .foregroundStyle(canSubmit ? Color.imbueInk : .secondary)
                }
                .disabled(!canSubmit)
            }
            .listRowBackground(canSubmit ? Color.imbueCream : Color.imbueFill)

            if server != nil {
                // Under the main action, quieter than it, as sign-in screens put the way back.
                Section {
                    Button("Use a Different Server", action: changeServer)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                .listSectionSpacing(.compact)
            }

            if let server {
                Section { QuickConnectPanel(server: server) }
                    .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: Metrics.formWidth)
        .frame(maxWidth: .infinity)
    }
    #endif

    private var header: some View {
        VStack(spacing: 6) {
            ImbueMark(size: Platform.isTV ? 88 : 64).padding(.bottom, Platform.isTV ? 8 : 4)
            Text("imbue").font(.largeTitle.bold())
            Text(server.map { "Sign in to \($0.info.serverName)" } ?? "Connect to your Jellyfin server")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var fields: some View {
        if server == nil {
            TextField("Server", text: $address, prompt: Text("jellyfin.local"))
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
        } else {
            TextField("Username", text: $username)
                .textContentType(.username)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            SecureField("Password", text: $password)
                .textContentType(.password)
        }
    }

    private var submitLabel: some View {
        Group {
            #if os(tvOS)
            if busy { ProgressView() } else { Text(server == nil ? "Continue" : "Sign In") }
            #else
            if busy { ProgressView().tint(Color.imbueInk) } else { Text(server == nil ? "Continue" : "Sign In").bold() }
            #endif
        }
    }

    private var suggestions: some View {
        // Servers this device is already signed in to aren't offered again, as when adding a second one.
        let foundIDs = Set(found.map(\.id))
        return ServerSuggestions(
            found: found.filter { !model.isSignedIn(serverID: $0.id, address: $0.address) },
            // A recent address for a server found on the network, or already signed in to, would repeat it.
            recent: model.recentServers.filter { address in
                guard let url = URL(string: address) else { return false }
                if let id = model.serverID(at: url), foundIDs.contains(id) { return false }
                return !model.isSignedIn(serverID: nil, address: url)
            },
            scanning: scanning) { picked in
            address = picked
            error = nil
            Task { await connect() }
        }
    }

    private func changeServer() {
        #if os(tvOS)
        phone.cancel()
        #endif
        withAnimation { server = nil; error = nil }
    }

    private func submit() async {
        server == nil ? await connect() : await signIn()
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
            model.remember(found)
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
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 20) {
                header.font(.headline).foregroundStyle(.secondary)
                rows(recentOnly)
            }
            #else
            Section { rows(recentOnly) } header: { header }
            #endif
        }
    }

    private var header: some View {
        HStack {
            Text("Servers")
            if scanning { ProgressView().controlSize(.mini) }
        }
    }

    @ViewBuilder private func rows(_ recentOnly: [String]) -> some View {
        ForEach(found) { server in
            row(server.info.serverName, detail: "\(server.address.host() ?? "") · Jellyfin \(server.info.version)",
                address: server.address.absoluteString, symbol: "wifi")
        }
        ForEach(recentOnly, id: \.self) { address in
            row(URL(string: address)?.host() ?? address, detail: address, address: address, symbol: "clock.arrow.circlepath")
        }
    }

    private func row(_ title: String, detail: String, address: String, symbol: String) -> some View {
        Button { pick(address) } label: {
            #if os(tvOS)
            // Hierarchical styles, so the row's content flips dark with the white focus platter.
            HStack(spacing: 24) {
                Image(systemName: symbol).foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            #else
            HStack {
                Image(systemName: symbol).foregroundStyle(Color.imbueAccent).frame(width: 24)
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.white)
                    Text(detail).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            #endif
        }
    }
}
