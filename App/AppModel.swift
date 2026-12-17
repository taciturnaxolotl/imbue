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
    /// Every account signed in on this device, each its own server and user with its own token.
    private(set) var sessions: [Session] = [] {
        didSet { clients = Self.clients(for: sessions, reusing: clients) }
    }
    /// A client per account, built once per session so their URL caches and state carry over.
    @ObservationIgnored private var clients: [JellyfinClient] = []
    /// The account browse screens and Settings are showing.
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
        sessions = Keychain.sessions
        clients = Self.clients(for: sessions, reusing: [])
        let active = UserDefaults.standard.string(forKey: Self.activeKey)
        client = (sessions.first { $0.accountID == active } ?? sessions.first).flatMap { session in clients.first { $0.session == session } }
        // didSet doesn't run for assignments in init.
        connectivity.server = client?.session.server
        downloads.connect(clients, active: client)
        connectivity.probe = { [weak self] in try await self?.client?.ping() }
        connectivity.onReconnect = { [weak self] in
            self?.libraryRevision += 1
            self?.downloads.refresh()
        }
        if let server = client?.session.server.absoluteString, !recentServers.contains(server) { recentServers.insert(server, at: 0) }
        if sessions.contains(where: { $0.serverID == nil }) { Task { await recordServerIDs() } }
        #if os(iOS)
        pairing = PairingListener(model: self)
        pairing?.start()
        #endif
    }

    /// Sessions saved before the server's id was kept learn it once, quietly, the next time each server answers.
    private func recordServerIDs() async {
        for session in sessions where session.serverID == nil {
            let probe = JellyfinClient(session: session, urlSession: Self.urlSession)
            guard let info = try? await probe.serverInfo(), let index = sessions.firstIndex(of: session) else { continue }
            let wasActive = client?.session == session
            sessions[index].serverID = info.id
            Keychain.sessions = sessions
            if wasActive { activate(sessions[index]) }
        }
    }

    func signIn(to server: DiscoveredServer, username: String, password: String) async throws {
        signIn(try await JellyfinClient.login(to: server, username: username, password: password, device: Self.device))
    }

    /// Takes over a session from either sign-in: password, or a Quick Connect code approved elsewhere. Signing in
    /// again to an account already here replaces its token; either way it becomes the one shown.
    func signIn(_ session: Session) {
        if let index = sessions.firstIndex(where: { $0.accountID == session.accountID }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        Keychain.sessions = sessions
        activate(session)
        recentServers = [session.server.absoluteString] + recentServers.filter { $0 != session.server.absoluteString }.prefix(4)
    }

    /// Shows another signed-in account.
    func switchTo(_ session: Session) {
        guard sessions.contains(session), client?.session != session else { return }
        player.stop()
        activate(session)
    }

    private func activate(_ session: Session?) {
        client = session.flatMap { session in clients.first { $0.session == session } }
        downloads.connect(clients, active: client)
        UserDefaults.standard.set(session?.accountID, forKey: Self.activeKey)
    }

    /// The client for the server `item` came from, or the account shown for items that don't say.
    func client(for item: Item) -> JellyfinClient? {
        item.serverID.flatMap { id in clients.first { $0.session.serverID == id } } ?? client
    }

    private static func clients(for sessions: [Session], reusing old: [JellyfinClient]) -> [JellyfinClient] {
        sessions.map { session in old.first { $0.session == session } ?? JellyfinClient(session: session, urlSession: urlSession) }
    }

    private static let activeKey = "activeAccount"

    /// Servers signed in to before, newest first, offered again on the login screen.
    var recentServers: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentServers") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "recentServers") }
    }

    /// Signs out of the account shown, ending its token on the server, and shows the next one if there is one.
    func signOut() {
        guard let old = client else { return }
        let reports = player.stop()
        // The Stopped report needs the token, so the logout waits for it.
        Task { _ = await reports?.value; await old.logout() }
        sessions.removeAll { $0 == old.session }
        Keychain.sessions = sessions
        // Another user on the same server still reads its cached answers.
        if !sessions.contains(where: { $0.server == old.session.server }) { ResponseCache.clear(server: old.session.server) }
        activate(sessions.first)
    }

    /// Sets a played or favorite flag on the server, then refreshes browse screens.
    func set(_ flag: UserFlag, _ on: Bool, for item: Item) async throws {
        guard let client = client(for: item) else { return }
        try await client.set(flag, on, item: item.id)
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
        guard let client = client(for: item) else { return }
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

extension Session {
    /// One per server and user: the server's id once known, else its address.
    var accountID: String { "\(serverID ?? server.absoluteString)|\(user.id)" }
}

/// The signed-in sessions live in the keychain because they carry access tokens; one item holds them all.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "sh.dunkirk.imbue",
        kSecAttrAccount as String: account,
    ] }

    static var sessions: [Session] {
        get {
            if let data = read("sessions") { return (try? JSONDecoder().decode([Session].self, from: data)) ?? [] }
            // Before several accounts, the one session had an item of its own.
            return read("session").flatMap { try? JSONDecoder().decode(Session.self, from: $0) }.map { [$0] } ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue), write(data, to: "sessions") else { return }
            SecItemDelete(query("session") as CFDictionary)
        }
    }

    private static func read(_ account: String) -> Data? {
        var result: AnyObject?
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    /// Updates in place, so the old item only goes once the new one is safely written.
    private static func write(_ data: Data, to account: String) -> Bool {
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
