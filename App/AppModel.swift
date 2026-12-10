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
    private(set) var playbackError: String?
    /// Bumped when playback ends so browse screens refetch watch state.
    var libraryRevision = 0
    let player: Player
    @ObservationIgnored private var playTask: Task<Void, Never>?
    var settings = PlayerSettings.load() {
        didSet { settings.save() }
    }

    init() {
        do {
            player = try Player()
        } catch {
            fatalError("AetherEngine failed to start: \(error)")
        }
        client = Keychain.session.map { JellyfinClient(session: $0) }
        if let server = client?.session.server.absoluteString, !recentServers.contains(server) { recentServers.insert(server, at: 0) }
    }

    func signIn(server: URL, username: String, password: String) async throws {
        let session = try await JellyfinClient.login(server: server, username: username,
                                                     password: password, device: Self.device)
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
        player.stop()
        let old = client
        Task { await old?.logout() }
        Keychain.session = nil
        client = nil
    }

    /// Marks an item watched or unwatched on the server, then refreshes browse screens.
    func setPlayed(_ played: Bool, for id: Item.ID) async throws {
        guard let client else { return }
        try await client.setPlayed(played, item: id)
        libraryRevision += 1
    }

    func setFavorite(_ favorite: Bool, for id: Item.ID) async throws {
        guard let client else { return }
        try await client.setFavorite(favorite, item: id)
        libraryRevision += 1
    }

    /// Fetches a fresh plan (so resume points and streams are current) and starts playback.
    /// `from` overrides the server's resume point; pass 0 to start over. A newer request cancels an older one.
    func play(_ item: Item, from start: TimeInterval? = nil) {
        guard let client else { return }
        playTask?.cancel()
        // The player screen goes up on the tap; negotiating with the server happens behind its spinner.
        isStartingPlayback = true
        playTask = Task {
            EngineLog.emit("[imbue] play requested: \(item.name)", category: .engine)
            defer { if !Task.isCancelled { isStartingPlayback = false } }
            do {
                let plan = try await client.playbackPlan(for: item, quality: settings.streamingQuality, startPosition: start)
                try Task.checkCancellation()
                try await player.play(plan, reportingTo: client, settings: settings)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                player.stop()
                playbackError = error.localizedDescription
            }
        }
    }

    private(set) var isStartingPlayback = false

    /// Ends playback, including one still negotiating with the server.
    func stopPlayback() {
        playTask?.cancel()
        isStartingPlayback = false
        player.stop()
    }

    var isPlayingBinding: Binding<Bool> {
        Binding { [self] in isStartingPlayback || player.plan != nil } set: { [self] presented in
            if !presented { stopPlayback() }
        }
    }

    var playbackErrorBinding: Binding<Bool> {
        Binding { self.playbackError != nil } set: { if !$0 { self.playbackError = nil } }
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
