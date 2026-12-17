import ServerKit
import SwiftUI

/// Who is signed in and where: the server's picture of the user, the server, and a guarded sign out.
struct AccountSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    @State private var account: JellyfinClient.Account?
    @State private var confirmingSignOut = false
    @State private var approvingSignIn = false

    var body: some View {
        let session = client.session
        Section {
            HStack(spacing: 16) {
                Avatar(name: session.user.name, url: account?.imageURL)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(session.user.name).font(.title2.bold())
                        if account?.isAdministrator == true {
                            Text("Admin").font(.caption2.bold()).textCase(.uppercase)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.imbueInk, in: .capsule)
                                .foregroundStyle(Color.imbueAccent)
                        }
                    }
                    Text(session.serverName).foregroundStyle(.white.opacity(0.85))
                    Text(serverLine).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                .lineLimit(1)
            }
            .padding(.vertical, 6)

            if Platform.opensLinks {
                Link(destination: client.webURL) {
                    Label("Open Jellyfin on the web", systemImage: "safari")
                }
            }
            #if os(iOS)
            Button { approvingSignIn = true } label: {
                Label("Sign In a TV", systemImage: "appletv")
            }
            .sheet(isPresented: $approvingSignIn) { ApproveSignInSheet() }
            #endif
            // tvOS turns a destructive row's red pale pink on the white focus platter; the dialog carries the warning there.
            Button("Sign Out", role: Platform.isTV ? nil : .destructive) { confirmingSignOut = true }
                .confirmationDialog("Sign out of \(session.serverName)?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                    Button("Sign Out", role: .destructive) { model.signOut() }
                } message: {
                    Text("Your watch history stays on the server.")
                }
        }
        .task { account = try? await client.account() }
    }

    /// "prattle:8096 · Jellyfin 10.11.2", the version arriving once the server answers.
    private var serverLine: String {
        let server = client.session.server
        let address = [server.host(), server.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
        return [address, account.map { "Jellyfin \($0.serverVersion)" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The other accounts signed in on this device, one tap from being shown, and a way to add another server.
struct OtherAccountsSection: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    /// A server from another device to sign in to here.
    @State private var joining: AccountHint?

    var body: some View {
        let others = model.sessions.filter { $0 != model.client?.session }
        if !model.suggestedAccounts.isEmpty {
            Section {
                ForEach(model.suggestedAccounts) { hint in
                    Button { joining = hint } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in to \(hint.serverName)")
                            Text("as \(hint.userName) · \(hint.server.host() ?? "")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button("Stop Suggesting", systemImage: "eye.slash", role: .destructive) { model.forget(hint) }
                    }
                }
            } header: {
                Text("On Your Other Devices")
            } footer: {
                Text("Each device signs in for itself, so signing out of one leaves the others signed in.")
            }
            .sheet(item: $joining) { hint in
                LoginView(address: hint.server.absoluteString) { joining = nil }
            }
            .onChange(of: model.client?.session) { joining = nil }
        }
        Section {
            ForEach(others, id: \.accountID) { session in
                Button { model.switchTo(session) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.serverName)
                        Text("\(session.user.name) · \(session.server.host() ?? "")").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button { adding = true } label: {
                Label("Add a Server", systemImage: "plus.circle")
            }
            .sheet(isPresented: $adding) {
                LoginView { adding = false }
            }
            // Signing in to the new server shows it, which is also the cue to put the sheet away.
            .onChange(of: model.client?.session) { adding = false }
        } header: {
            if !others.isEmpty { Text("Other Accounts") }
        }
    }
}

/// The user's server picture, or their initial on the icon's blue while it loads or when they have none.
private struct Avatar: View {
    let name: String
    let url: URL?
    private let size: CGFloat = 64

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                LinearGradient(colors: [Color.imbueInk, Color.imbueIconBackground], startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.imbueAccent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay { Circle().strokeBorder(.white.opacity(0.1)) }
        .accessibilityHidden(true)
    }
}
