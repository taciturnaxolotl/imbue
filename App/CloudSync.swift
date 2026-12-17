import Foundation
import PlayerKit
import ServerKit

/// An account signed in on some device of the user's, without its token: enough to offer signing in here too.
struct AccountHint: Codable, Hashable, Identifiable {
    let server: URL
    let serverName: String
    let serverID: String?
    let userID: String
    let userName: String

    var id: String { "\(serverID ?? server.absoluteString)|\(userID)" }

    init(_ session: Session) {
        server = session.server
        serverName = session.serverName
        serverID = session.serverID
        userID = session.user.id
        userName = session.user.name
    }
}

/// What follows the user between their devices through iCloud's key-value store: skip and subtitle choices, the
/// Home layout, recent servers, and which accounts they use. Tokens never go: each device signs in for itself, so
/// the server sees each device and signing out of one leaves the rest. Output, quality and download settings
/// stay on each device, since they depend on its screen, receiver and storage.
@MainActor
final class CloudSync {
    private let store = NSUbiquitousKeyValueStore.default
    private unowned let model: AppModel
    private var observer: NSObjectProtocol?
    /// Set while applying another device's values, so they aren't written straight back.
    private var applying = false

    enum Key {
        static let segmentSkipping = "segmentSkipping"
        static let subtitleScale = "subtitleScale"
        static let homeLayout = "homeLayout"
        static let recentServers = "recentServers"
        static let accounts = "accounts"
    }

    init(model: AppModel) {
        self.model = model
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                          object: store, queue: .main) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            MainActor.assumeIsolated { self?.pull(keys) }
        }
        store.synchronize()
        pull(nil)
        push()
    }

    /// The accounts the user is signed in to on any device, this one's included.
    var accounts: [AccountHint] {
        store.data(forKey: Key.accounts).flatMap { try? JSONDecoder().decode([AccountHint].self, from: $0) } ?? []
    }

    /// Writes this device's values. The store keeps the last writer per key; accounts and recent servers merge.
    func push() {
        guard !applying else { return }
        store.set(model.settings.segmentSkipping.rawValue, forKey: Key.segmentSkipping)
        store.set(model.settings.subtitleScale, forKey: Key.subtitleScale)
        store.set(try? JSONEncoder().encode(model.homeLayout), forKey: Key.homeLayout)
        let recent = model.recentServers
        store.set(Array((recent + (store.array(forKey: Key.recentServers) as? [String] ?? []).filter { !recent.contains($0) }).prefix(5)),
                  forKey: Key.recentServers)
        let mine = model.sessions.map(AccountHint.init)
        let accounts = mine + self.accounts.filter { hint in !mine.contains { $0.id == hint.id } }
        store.set(try? JSONEncoder().encode(accounts), forKey: Key.accounts)
    }

    /// Stops offering an account on every device; ones still signed in somewhere come back from there.
    func forget(_ hint: AccountHint) {
        store.set(try? JSONEncoder().encode(accounts.filter { $0.id != hint.id }), forKey: Key.accounts)
        model.cloudAccountsChanged()
    }

    private func pull(_ keys: [String]?) {
        applying = true
        defer { applying = false }
        let changed = { (key: String) in keys?.contains(key) ?? true }
        var settings = model.settings
        if changed(Key.segmentSkipping), let raw = store.string(forKey: Key.segmentSkipping),
           let value = PlayerSettings.SegmentSkipping(rawValue: raw) { settings.segmentSkipping = value }
        if changed(Key.subtitleScale), store.object(forKey: Key.subtitleScale) != nil { settings.subtitleScale = store.double(forKey: Key.subtitleScale) }
        if settings != model.settings { model.settings = settings }
        if changed(Key.homeLayout), let data = store.data(forKey: Key.homeLayout),
           let layout = try? JSONDecoder().decode(HomeLayout.self, from: data), layout != model.homeLayout { model.homeLayout = layout }
        if changed(Key.recentServers), let remote = store.array(forKey: Key.recentServers) as? [String] {
            let local = model.recentServers
            let merged = Array((local + remote.filter { !local.contains($0) }).prefix(5))
            if merged != local { model.recentServers = merged }
        }
        if changed(Key.accounts) { model.cloudAccountsChanged() }
    }
}
