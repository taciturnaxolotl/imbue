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
        didSet {
            clients = Self.clients(for: sessions, reusing: clients)
            cloud?.push()
            cloudAccountsChanged()
        }
    }
    /// Accounts used on the user's other devices and not signed in to here, to offer signing in.
    private(set) var suggestedAccounts: [AccountHint] = []
    @ObservationIgnored private var cloud: CloudSync?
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
    let remote = RemoteControl()
    var settings = PlayerSettings.load() {
        didSet {
            settings.save()
            cloud?.push()
        }
    }
    var homeLayout = HomeLayout.load() {
        didSet {
            homeLayout.save()
            cloud?.push()
        }
    }
    private var resumePoints = ResumePoints.load(from: Screenshots.defaults) {
        didSet { resumePoints.save(to: Screenshots.defaults) }
    }
    #if os(iOS)
    /// A TV asking, over the pairing link, to be signed in with this account.
    var pendingSignIn: SignInRequest?
    @ObservationIgnored private var pairing: PairingListener?
    #endif

    init() {
        player = Player()
        player.onProgress = { [weak self] item, position, client in
            self?.resumePoints.watched(item, to: position, account: client.session.accountID)
        }
        player.onSessionEnded = { [weak self] ended in self?.sessionEnded(ended) }
        player.onCreditsSkipped = { [weak self] in self?.playUpNext() }
        sessions = Keychain.sessions
        clients = Self.clients(for: sessions, reusing: [])
        let active = Screenshots.defaults.string(forKey: Self.activeKey)
        client = (sessions.first { $0.accountID == active } ?? sessions.first).flatMap { session in clients.first { $0.session == session } }
        // didSet doesn't run for assignments in init.
        connectivity.server = client?.session.server
        downloads.sync = { [weak self] in await self?.syncWatched() }
        downloads.playing = { [weak self] in self?.player.item?.id }
        downloads.connect(clients, active: client)
        connectivity.probe = { [weak self] in try await self?.client?.ping() }
        connectivity.onReconnect = { [weak self] in
            self?.libraryRevision += 1
            self?.downloads.refresh()
            if !Screenshots.enabled { self?.remote.connect(self?.client) }
        }
        remote.onPlay = { [weak self] item, start in
            self?.playLocal(item, from: start)
        }
        remote.onPlaystate = { [weak self] command, seekPosition in
            self?.player.handle(command, seekPosition: seekPosition)
        }
        remote.onGeneralCommand = { [weak self] command in
            self?.player.handle(command)
        }
        if Keychain.isLocked { restoreSessionsOnceUnlocked() }
        if let server = client?.session.server.absoluteString, !recentServers.contains(server) { recentServers.insert(server, at: 0) }
        if sessions.contains(where: { $0.serverID == nil }) { Task { await recordServerIDs() } } else { adoptLegacyLayout() }
        // A screenshot run signs in to Jellyfin's demo on its own accounts, and shares nothing with other devices.
        if Screenshots.enabled {
            if sessions.isEmpty { Task { try? await signIn(to: ServerDiscovery.find(Screenshots.server, device: Self.device), username: "demo", password: "") } }
            return
        }
        #if os(iOS)
        pairing = PairingListener(model: self)
        pairing?.start()
        #endif
        cloud = CloudSync(model: self)
        cloudAccountsChanged()
        remote.connect(client)
    }

    /// Launched in the background before the device's first unlock, the accounts can't be read until the app is opened.
    private func restoreSessionsOnceUnlocked() {
        #if canImport(UIKit)
        Task {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification).map({ _ in }) {
                let saved = Keychain.sessions
                guard !Keychain.isLocked else { continue }
                sessions = saved
                resumePoints = ResumePoints.load(from: Screenshots.defaults)
                let active = Screenshots.defaults.string(forKey: Self.activeKey)
                activate(saved.first { $0.accountID == active } ?? saved.first)
                return
            }
        }
        #endif
    }

    /// Another device signed in or out somewhere, or this one did.
    func cloudAccountsChanged() {
        // Any account on a server this device already uses is left out, whoever it signs in as.
        suggestedAccounts = (cloud?.accounts ?? []).filter { !isSignedIn(serverID: $0.serverID, address: $0.server) }
    }

    /// Whether this device has an account on the server: by its id when both sides know it, else its address.
    /// One server can answer at several addresses (a name, its IP), so an address the server's id is known for
    /// counts as that server wherever it was signed in from.
    func isSignedIn(serverID: String?, address: URL?) -> Bool {
        let id = serverID ?? address.flatMap(self.serverID(at:))
        return sessions.contains { session in
            if let id, let known = session.serverID ?? self.serverID(at: session.server) { return id == known }
            guard let address else { return false }
            return Self.sameServer(session.server, address)
        }
    }

    /// The id of the server last seen answering at `address`.
    func serverID(at address: URL) -> String? {
        knownServers[Self.addressKey(address)]
    }

    /// Notes which server answered at an address, as discovery, sign-in and lookups find out.
    func remember(_ server: DiscoveredServer) {
        let key = Self.addressKey(server.address)
        guard knownServers[key] != server.id else { return }
        knownServers[key] = server.id
    }

    /// Address (host:port) to server id, kept on this device.
    private var knownServers: [String: String] {
        get { Screenshots.defaults.dictionary(forKey: "knownServers") as? [String: String] ?? [:] }
        set { Screenshots.defaults.set(newValue, forKey: "knownServers") }
    }

    private static func addressKey(_ url: URL) -> String {
        "\(url.host()?.lowercased() ?? ""):\(url.port ?? (url.scheme == "https" ? 443 : 80))"
    }

    /// Host and port, ignoring case, scheme and any trailing path.
    private static func sameServer(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
        return a.host()?.lowercased() == b.host()?.lowercased() && port(a) == port(b)
    }

    /// Stops suggesting an account on every device.
    func forget(_ hint: AccountHint) {
        cloud?.forget(hint)
    }

    /// Sessions saved before the server's id was kept learn it once, quietly, the next time each server answers.
    private func recordServerIDs() async {
        for session in sessions where session.serverID == nil {
            let probe = JellyfinClient(session: session, urlSession: Self.urlSession)
            guard let info = try? await probe.serverInfo(), let index = sessions.firstIndex(of: session) else { continue }
            let wasActive = client?.session == session
            let old = sessions[index].accountID
            sessions[index].serverID = info.id
            resumePoints.rename(account: old, to: sessions[index].accountID)
            Keychain.sessions = sessions
            if wasActive { activate(sessions[index]) }
        }
        adoptLegacyLayout()
    }

    /// Home rows saved before servers were recorded belong to the one server there was.
    private func adoptLegacyLayout() {
        guard sessions.count == 1, let serverID = sessions[0].serverID else { return }
        var layout = homeLayout
        layout.adopt(serverID: serverID)
        if layout != homeLayout { homeLayout = layout }
    }

    func signIn(to server: DiscoveredServer, username: String, password: String) async throws {
        signIn(try await JellyfinClient.login(to: server, username: username, password: password, device: Self.device))
    }

    /// Takes over a session from either sign-in: password, or a Quick Connect code approved elsewhere. Signing in
    /// again to an account already here replaces its token; either way it becomes the one shown.
    func signIn(_ session: Session) {
        if let id = session.serverID { knownServers[Self.addressKey(session.server)] = id }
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
        Screenshots.defaults.set(session?.accountID, forKey: Self.activeKey)
        if !Screenshots.enabled { remote.connect(client) }
    }

    /// Runs `fetch` against the shown account and every other signed-in server, shown first. Only the shown
    /// account's answer counts toward going offline or failing; another server being down just leaves its part
    /// out. One account per server, so two users there don't repeat each other.
    func everyServer<T: Sendable>(from shown: JellyfinClient, _ fetch: @escaping @Sendable (JellyfinClient) async throws -> T) async throws -> [T] {
        var seen: Set<String> = [shown.session.serverID ?? shown.session.server.absoluteString]
        let others = clients.filter { seen.insert($0.session.serverID ?? $0.session.server.absoluteString).inserted }
        async let mine = fetch(shown)
        let theirs = await ResponseCache.$usage.withValue(nil) {
            await withTaskGroup(of: (Int, T?).self) { group in
                for (index, client) in others.enumerated() { group.addTask { (index, await Self.promptly(client, fetch)) } }
                var answers: [(Int, T?)] = []
                for await answer in group { answers.append(answer) }
                return answers.sorted { $0.0 < $1.0 }.compactMap(\.1)
            }
        }
        return [try await mine] + theirs
    }

    /// What `fetch` gets from a server that isn't the one shown: its last answers when it takes long to give new ones,
    /// so it doesn't hold up the rest. The new ones still land in the cache for next time.
    private nonisolated static func promptly<T: Sendable>(_ client: JellyfinClient, _ fetch: @escaping @Sendable (JellyfinClient) async throws -> T) async -> T? {
        let live = Task { try? await fetch(client) }
        let (first, answer) = AsyncStream<T?>.makeStream()
        Task { _ = answer.yield(await live.value) }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(4))
            _ = answer.yield(nil)
        }
        defer { deadline.cancel() }
        for await value in first {
            if let value { return value }
            break
        }
        if let cached = await ResponseCache.$only.withValue(true, operation: { try? await fetch(client) }) { return cached }
        return await live.value
    }

    func home(from shown: JellyfinClient) async throws -> Home {
        Home.merged(try await everyServer(from: shown) { try await $0.home() })
    }

    /// A library's name, with its server's when more than one server is signed in, as "Movies · prattle".
    func libraryName(_ library: Item) -> String {
        let servers = Set(sessions.map { $0.serverID ?? $0.server.absoluteString })
        guard servers.count > 1, let server = sessions.first(where: { $0.serverID == library.serverID })?.serverName else { return library.name }
        return "\(library.name) · \(server)"
    }

    /// The client for the server `item` came from: the account shown when it is on that server, or the item doesn't say.
    func client(for item: Item) -> JellyfinClient? {
        guard let id = item.serverID, client?.session.serverID != id else { return client }
        return clients.first { $0.session.serverID == id } ?? client
    }

    private static func clients(for sessions: [Session], reusing old: [JellyfinClient]) -> [JellyfinClient] {
        sessions.map { session in old.first { $0.session == session } ?? JellyfinClient(session: session, urlSession: urlSession) }
    }

    private static let activeKey = "activeAccount"

    /// Servers signed in to before, newest first, offered again on the login screen.
    var recentServers: [String] {
        get { Screenshots.defaults.stringArray(forKey: "recentServers") ?? [] }
        set {
            Screenshots.defaults.set(newValue, forKey: "recentServers")
            cloud?.push()
        }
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
        if flag == .played {
            resumePoints.forget(item, account: client.session.accountID)
            downloads.mark(item, played: on)
        }
        libraryRevision += 1
    }

    /// Deletes an item from the server `client` is signed in to, then refreshes browse screens. Downloads of it stay.
    func delete(_ item: Item, from client: JellyfinClient) async throws {
        try await client.delete(item.id)
        // Keeping up with a show after losing part of it would clear out the downloaded episodes.
        downloads.keep(series: item.seriesID ?? item.id, false)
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

    /// The episode after the one playing, looked up as it starts; nil for anything else and at the end of a show.
    private(set) var upNext: Item?
    @ObservationIgnored private var upNextLookup: Task<Item?, Never>?

    /// `item` as last watched on this device, where the server has nothing yet or is still catching up.
    func resuming(_ item: Item) -> Item {
        guard item.type.isPlayable, let client = client(for: item) else { return item }
        return resumePoints.applied(to: item, cached: isOffline, account: client.session.accountID)
    }

    /// Starts an item: on the targeted remote device if one is selected on iOS, otherwise locally.
    /// `from` overrides the item's resume point; pass 0 to start over.
    func play(_ item: Item, from start: TimeInterval? = nil, source: String? = nil) {
        #if os(iOS)
        if let target = remote.targetSession, remote.canPlayRemotely(item) {
            remote.play(resuming(item), from: start, on: target)
            return
        }
        #endif
        playLocal(item, from: start, source: source)
    }

    /// Plays an item on this device, replacing whatever plays: its download if there is one, else from the server.
    func playLocal(_ item: Item, from start: TimeInterval? = nil, source: String? = nil) {
        guard let client = client(for: item) else { return }
        let item = resuming(item)
        playSource = source
        if let plan = downloads.localPlayback(for: item, from: start) {
            player.play(plan, client: client, settings: settings)
        } else {
            player.play(item, from: start, client: client, settings: settings)
        }
        upNext = nil
        let lookup = Task { await episode(after: item) }
        upNextLookup = lookup
        Task {
            let next = await lookup.value
            // Something else may have started meanwhile.
            if player.item?.id == item.id { upNext = next }
        }
    }

    /// Shows where a session got to at once, and refetches when the server has heard of it. What it didn't hear waits
    /// in `resumePoints` for `syncWatched`.
    private func sessionEnded(_ ended: EndedSession) {
        let account = ended.client.session.accountID
        let point = resumePoints.point(for: ended.item.id, account: account)
        downloads.watched(resumePoints.applied(to: ended.item, cached: true, account: account))
        Task {
            let reported = await ended.reported.value
            EngineLog.emit("[imbue] session ended: \(ended.item.name) at \(Int(ended.position))s, reported \(reported)", category: .engine)
            if reported, let point { await delivered(point, to: ended.client) }
            libraryRevision += 1
            if reported { await downloads.ended(ended.item) }
        }
    }

    /// The server has a session's stop. That says only where it stopped, so a finish it may have missed is told apart.
    private func delivered(_ point: ResumePoints.Point, to client: JellyfinClient) async {
        if point.played || point.owesPlayed { guard (try? await client.save(point)) != nil else { return } }
        settle(point, with: client)
    }

    /// The server has `point`. Once screens have had time to fetch the item again, notes whether it carries a date there,
    /// whose going missing later means it was marked unwatched.
    private func settle(_ point: ResumePoints.Point, with client: JellyfinClient) {
        let account = client.session.accountID
        resumePoints.sent(point, account: account)
        Task {
            try? await Task.sleep(for: .seconds(60))
            guard let data = try? await client.userData(of: point.itemID), data.lastPlayedDate != nil else { return }
            resumePoints.sent(point, dated: true, account: account)
        }
    }

    /// Tells each server what it missed, unless it has since heard of something later from another device.
    private func syncWatched() async {
        var told = false
        for client in clients {
            let account = client.session.accountID
            for point in resumePoints.unsent(account: account) {
                do {
                    let data = try await client.userData(of: point.itemID)
                    // What is playing reports for itself.
                    if point.itemID == player.item?.id { continue }
                    if let data {
                        let outranked = ResumePoints.outranks(data, point)
                        if !outranked || ((point.played || point.owesPlayed) && data.played != true) {
                            try await client.save(point, finishOnly: outranked)
                            told = true
                        }
                    }
                    settle(point, with: client)
                } catch JellyfinError.http(let status, _) where (400..<500).contains(status) && ![408, 429].contains(status) {
                    // The server won't have it, now or later.
                    resumePoints.sent(point, account: account)
                } catch {
                    break
                }
            }
        }
        if told { libraryRevision += 1 }
    }

    private func episode(after item: Item) async -> Item? {
        if isOffline { return item.following(in: offline.downloads.map(\.item).filter { $0.seriesID == item.seriesID }) }
        return try? await client(for: item)?.episode(after: item)
    }

    /// The next episode credits lead on to; nil over any other segment.
    private func upNext(over segment: MediaSegment) -> Item? { segment.type == .outro ? upNext : nil }

    func skipTitle(for segment: MediaSegment) -> String {
        upNext(over: segment) == nil ? segment.skipTitle : "Next Episode"
    }

    /// Going to the next episode ends this one at its very end, which is what has the server count it as watched.
    func skip(_ segment: MediaSegment) { player.skipSegment(toEnd: upNext(over: segment) != nil) }

    /// Goes on to the next episode, or closes the player when there is none.
    private func playUpNext() {
        let ended = player.item?.id
        Task {
            // Credits can be skipped before the next episode has been looked up.
            let next = await upNextLookup?.value
            // The viewer may have closed it, or gone back to watch on.
            guard player.item?.id == ended, player.creditsSkipped else { return }
            EngineLog.emit("[imbue] credits skipped, next \(next?.name ?? "none")", category: .engine)
            // Picture in Picture closes with its item, which would stop the next one as it started.
            guard let next, !player.engine.pictureInPictureActive else { return stopPlayback() }
            // The same source, so the player still zooms back to where it was opened from.
            playLocal(next, source: playSource)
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
        kSecAttrService as String: Screenshots.enabled ? "sh.dunkirk.imbue.screenshots" : "sh.dunkirk.imbue",
        kSecAttrAccount as String: account,
    ] }

    static var sessions: [Session] {
        get {
            if let data = read("sessions") { return (try? JSONDecoder().decode([Session].self, from: data)) ?? [] }
            guard !isLocked else { return [] }
            // Before several accounts, the one session had an item of its own.
            return read("session").flatMap { try? JSONDecoder().decode(Session.self, from: $0) }.map { [$0] } ?? []
        }
        set {
            guard !isLocked, let data = try? JSONEncoder().encode(newValue), write(data, to: "sessions") else { return }
            SecItemDelete(query("session") as CFDictionary)
        }
    }

    /// Whether the last read was refused rather than finding nothing; saving then would replace accounts never seen.
    nonisolated(unsafe) private(set) static var isLocked = false

    private static func read(_ account: String) -> Data? {
        var result: AnyObject?
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        isLocked = ![errSecSuccess, errSecItemNotFound].contains(status)
        guard status == errSecSuccess else { return nil }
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

/// App Store screenshots: launched with `-screenshots` by the UI tests, the app keeps its own accounts and
/// defaults apart from the real ones and signs in to Jellyfin's public demo, whose films are public domain or
/// Creative Commons. Debug builds only.
enum Screenshots {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-screenshots")
    #else
    static let enabled = false
    #endif
    static let server = "https://demo.jellyfin.org/stable"
    nonisolated(unsafe) static let defaults = enabled ? UserDefaults(suiteName: "sh.dunkirk.imbue.screenshots")! : .standard
}
