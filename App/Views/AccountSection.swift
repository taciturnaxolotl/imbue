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
        #if os(tvOS)
        // A profile above the list, as tvOS's own account pages have it, rather than a row that can't take focus.
        Section {
            VStack(spacing: 10) {
                Avatar(name: session.user.name, url: account?.imageURL, size: 150)
                    .padding(.bottom, 6)
                nameLine(session)
                Text(serverLine).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        }
        .listRowBackground(Color.clear)
        #endif
        Section {
            #if os(iOS)
            HStack(spacing: 16) {
                Avatar(name: session.user.name, url: account?.imageURL, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    nameLine(session)
                    Text(serverLine).font(.caption).foregroundStyle(Color.imbueSecondary)
                }
                .lineLimit(1)
            }
            .padding(.vertical, 6)
            #endif

            if Platform.opensLinks {
                Link(destination: client.webURL) {
                    Label("Open Jellyfin on the web", systemImage: "safari")
                }
            }
            #if os(iOS)
            Button { approvingSignIn = true } label: {
                Label("Sign In Another Device", systemImage: "person.badge.key")
            }
            .sheet(isPresented: $approvingSignIn) { ApproveSignInSheet() }
            #endif
            Button(role: .destructive) { confirmingSignOut = true } label: { DestructiveLabel("Sign Out") }
                .confirmationDialog("Sign out of \(session.serverName)?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                    Button("Sign Out", role: .destructive) { model.signOut() }
                } message: {
                    Text("Your watch history stays on the server.")
                }
        }
        .task(id: client.session) {
            // The account answers alongside everything else at launch, so a busy server gets a few more chances.
            for delay in [0, 3, 10] {
                try? await Task.sleep(for: .seconds(delay))
                if let answer = try? await client.account() { account = answer; return }
            }
        }
    }

    /// The user's name, with an Admin badge for administrators, and on iOS the server under it.
    @ViewBuilder private func nameLine(_ session: Session) -> some View {
        HStack(spacing: 8) {
            Text(session.user.name).font(.title2.bold())
            if account?.isAdministrator == true {
                Text("Admin").font(.caption2.bold()).textCase(.uppercase)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.imbueInk, in: .capsule)
                    .foregroundStyle(Color.imbueAccent)
            }
        }
        #if os(iOS)
        Text(session.serverName).foregroundStyle(.white.opacity(0.85))
        #endif
    }

    /// "prattle:8096 · Jellyfin 10.11.2", the version arriving once the server answers; on tvOS led by its name.
    private var serverLine: String {
        let server = client.session.server
        let address = [server.host(), server.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
        let name = Platform.isTV && client.session.serverName != server.host() ? client.session.serverName : nil
        return [name, address, account.map { "Jellyfin \($0.serverVersion)" }].compactMap { $0 }.joined(separator: " · ")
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
            .loginCover(item: $joining) { hint in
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
            .loginCover(isPresented: $adding) {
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
    let size: CGFloat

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

/// A destructive row's title. tvOS draws a destructive label pale pink on the white focus platter, so there it
/// turns a deep red on focus; elsewhere the role's own red stands.
struct DestructiveLabel: View {
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        #if os(tvOS)
        if enabled {
            Text(title).foregroundStyle(focused ? Color(red: 0.75, green: 0.1, blue: 0.1) : .red)
        } else {
            Text(title)
        }
        #else
        Text(title)
        #endif
    }
}

extension View {
    /// The login screen over Settings: full screen on tvOS, whose sheets are too narrow for it; a sheet elsewhere.
    @ViewBuilder func loginCover(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }

    @ViewBuilder func loginCover<Item: Identifiable>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        #if os(tvOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}
