import AetherEngine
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
    private(set) var client: JellyfinClient?
    /// Bumped when watch state changes (a played or favorite flag, a playback session) so browse screens refetch.
    var libraryRevision = 0
    let player: Player
    var settings = PlayerSettings.load() {
        didSet { settings.save() }
    }

    init() {
        do {
            player = try Player()
        } catch {
            fatalError("AetherEngine failed to start: \(error)")
        }
        player.onSessionEnded = { [weak self] in self?.libraryRevision += 1 }
        client = Keychain.session.map { JellyfinClient(session: $0) }
        if let server = client?.session.server.absoluteString, !recentServers.contains(server) { recentServers.insert(server, at: 0) }
    }

    func signIn(to server: DiscoveredServer, username: String, password: String) async throws {
        let session = try await JellyfinClient.login(to: server, username: username, password: password, device: Self.device)
        Keychain.session = session
        client = JellyfinClient(session: session)
        recentServers = [session.server.absoluteString] + recentServers.filter { $0 != session.server.absoluteString }.prefix(4)
    }

    /// Servers signed in to before, newest first, offered again on the login screen.
    var recentServers: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentServers") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "recentServers") }
    }

    func signOut() {
        stopPlayback()
        let old = client
        Task { await old?.logout() }
        Keychain.session = nil
        client = nil
    }

    /// Sets a played or favorite flag on the server, then refreshes browse screens.
    func set(_ flag: UserFlag, _ on: Bool, for id: Item.ID) async throws {
        guard let client else { return }
        try await client.set(flag, on, item: id)
        libraryRevision += 1
    }

    /// Flips a flag on screen at once, then on the server, rolling back if the server refuses.
    func toggle(_ flag: UserFlag, on item: Binding<Item>) {
        let id = item.wrappedValue.id
        let on = item.wrappedValue.userData?[keyPath: flag.field] != true
        item.wrappedValue.userData = item.wrappedValue.userData ?? UserData()
        item.wrappedValue.userData?[keyPath: flag.field] = on
        Task {
            do {
                try await set(flag, on, for: id)
            } catch {
                item.wrappedValue.userData?[keyPath: flag.field] = !on
            }
        }
    }

    /// Starts an item, replacing whatever plays. `from` overrides the server's resume point; pass 0 to start over.
    func play(_ item: Item, from start: TimeInterval? = nil) {
        guard let client else { return }
        player.play(item, from: start, client: client, settings: settings)
    }

    func stopPlayback() {
        player.stop()
    }

    var playbackErrorBinding: Binding<Bool> {
        Binding { self.player.error != nil } set: { if !$0 { self.player.dismissError() } }
    }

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
