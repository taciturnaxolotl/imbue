import AetherEngine
import DownloadKit
import Foundation
import PlayerKit
import ServerKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class AppModel {
    private(set) var client: JellyfinClient? {
        didSet { connectivity.server = client?.session.server }
    }
    /// Bumped when watch state changes (a played or favorite flag, a playback session) so browse screens refetch.
    var libraryRevision = 0
    let player: Player
    let downloads = Downloads()
    let connectivity = Connectivity()
    var settings = PlayerSettings.load() {
        didSet { settings.save() }
    }
    var homeLayout = HomeLayout.load() {
        didSet { homeLayout.save() }
    }
    #if os(iOS)
    /// A TV asking, over the pairing link, to be signed in with this account.
    var pendingSignIn: SignInRequest?
    @ObservationIgnored private var pairing: PairingListener?
    #endif

    init() {
        do {
            player = try Player()
        } catch {
            fatalError("AetherEngine failed to start: \(error)")
        }
        player.onSessionEnded = { [weak self] ended in
            EngineLog.emit("[imbue] session ended: \(ended.item.name) at \(Int(ended.position))s, reported \(ended.reported)", category: .engine)
            self?.libraryRevision += 1
            self?.downloads.sessionEnded(ended.item.id, at: ended.position, reported: ended.reported)
        }
        client = Keychain.session.map { JellyfinClient(session: $0, urlSession: Self.urlSession) }
        // didSet doesn't run for assignments in init.
        connectivity.server = client?.session.server
        downloads.connect(client)
        connectivity.probe = { [weak self] in try await self?.client?.ping() }
        connectivity.onReconnect = { [weak self] in
            self?.libraryRevision += 1
            self?.downloads.refresh()
        }
        if let server = client?.session.server.absoluteString, !recentServers.contains(server) { recentServers.insert(server, at: 0) }
        if client?.session.serverID == nil { Task { await recordServerID() } }
        #if os(iOS)
        pairing = PairingListener(model: self)
        pairing?.start()
        #endif
    }

    /// Sessions saved before the server's id was kept learn it once, quietly, the next time the server answers.
    private func recordServerID() async {
        guard let client, client.session.serverID == nil, let info = try? await client.serverInfo(),
              self.client?.session == client.session else { return }
        var session = client.session
        session.serverID = info.id
        Keychain.session = session
        self.client = JellyfinClient(session: session, urlSession: Self.urlSession)
        downloads.connect(self.client)
    }

    func signIn(to server: DiscoveredServer, username: String, password: String) async throws {
        signIn(try await JellyfinClient.login(to: server, username: username, password: password, device: Self.device))
    }

    /// Takes over a session from either sign-in: password, or a Quick Connect code approved elsewhere.
    func signIn(_ session: Session) {
        Keychain.session = session
        client = JellyfinClient(session: session, urlSession: Self.urlSession)
        downloads.connect(client)
        recentServers = [session.server.absoluteString] + recentServers.filter { $0 != session.server.absoluteString }.prefix(4)
    }

    /// Servers signed in to before, newest first, offered again on the login screen.
    var recentServers: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentServers") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "recentServers") }
    }

    func signOut() {
        let reports = player.stop()
        let old = client
        // The Stopped report needs the token, so the logout waits for it.
        Task { _ = await reports?.value; await old?.logout() }
        Keychain.session = nil
        client = nil
        downloads.connect(nil)
        if let server = old?.session.server { ResponseCache.clear(server: server) }
    }

    /// Sets a played or favorite flag on the server, then refreshes browse screens.
    func set(_ flag: UserFlag, _ on: Bool, for id: Item.ID) async throws {
        guard let client else { return }
        try await client.set(flag, on, item: id)
        libraryRevision += 1
    }

    /// Refetches every browse screen, for changes made somewhere else; offline, asks the server whether it is back.
    func refresh() {
        libraryRevision += 1
        if isOffline { Task { await connectivity.check() } }
    }

    var isOffline: Bool { connectivity.isOffline }

    /// The finished downloads as offline screens browse them, rebuilt only when those change.
    var offline: OfflineLibrary {
        let completed = downloads.downloads.filter { $0.state == .completed }
        if let offlineCache, offlineCache.downloads == completed { return offlineCache }
        let library = OfflineLibrary(completed)
        offlineCache = library
        return library
    }

    @ObservationIgnored private var offlineCache: OfflineLibrary?

    /// The `playSource` id playback was started from, for the player to zoom out of.
    private(set) var playSource: String?

    /// Starts an item, replacing whatever plays: its download if there is one, else from the server.
    /// `from` overrides the item's resume point; pass 0 to start over.
    func play(_ item: Item, from start: TimeInterval? = nil, source: String? = nil) {
        guard let client else { return }
        playSource = source
        if let plan = downloads.localPlayback(for: item, from: start) {
            player.play(plan, client: client, settings: settings)
        } else {
            player.play(item, from: start, client: client, settings: settings)
        }
    }

    func stopPlayback() {
        player.stop()
    }

    var playbackErrorBinding: Binding<Bool> {
        Binding { self.player.error != nil } set: { if !$0 { self.player.dismissError() } }
    }

    /// Gives up on an unanswered request in seconds rather than a minute, so an unreachable server shows as offline soon.
    private static let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    static let device: DeviceIdentity = {
        let key = "deviceID"
        let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        #if canImport(UIKit)
        let name = UIDevice.current.name
        #else
        let name = Host.current().localizedName ?? "Mac"
        #endif
        return DeviceIdentity(device: name, deviceID: id, version: version)
    }()
}

/// The signed-in session lives in the keychain because it carries the access token.
enum Keychain {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "sh.dunkirk.imbue",
        kSecAttrAccount as String: "session",
    ] }

    static var session: Session? {
        get {
            var result: AnyObject?
            var lookup = query
            lookup[kSecReturnData as String] = true
            guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
            return try? JSONDecoder().decode(Session.self, from: data)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else { return }
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
