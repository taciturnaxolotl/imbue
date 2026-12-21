import Foundation
import PlayerKit
import ServerKit

/// Coordinates Jellyfin remote control over `/socket` and `/Sessions`:
/// - On every platform, advertises capabilities and executes incoming `Play` / `Playstate` commands locally.
/// - On iOS, subscribes to controllable sessions (such as an Apple TV) so the viewer can control playback
///   and send items to play on another device.
@MainActor
@Observable
final class RemoteControl {
    /// Other controllable sessions on the active server, playing devices first.
    private(set) var sessions: [RemoteSession] = []
    /// When set on iOS, Play actions send items to this remote session instead of playing locally.
    var targetSessionID: String?
    /// Timestamp of the last snapshot, used to interpolate the playhead smoothly between server updates.
    private(set) var updatedAt = Date.now
    /// Last command error, if any, surfaced briefly.
    var error: String?

    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var socket: SessionSocket?
    @ObservationIgnored private var listener: Task<Void, Never>?

    @ObservationIgnored var onPlay: (@MainActor (Item, TimeInterval?) -> Void)?
    @ObservationIgnored var onPlaystate: (@MainActor (PlaystateCommand, TimeInterval?) -> Void)?
    @ObservationIgnored var onGeneralCommand: (@MainActor (RemoteGeneralCommand) -> Void)?

    #if os(iOS)
    private static let isController = true
    #else
    private static let isController = false
    #endif

    /// The remote session explicitly targeted for "Play on ...".
    var targetSession: RemoteSession? {
        guard let targetSessionID else { return nil }
        return sessions.first { $0.id == targetSessionID }
    }

    /// The session shown in the iOS Now Playing / remote bar: the chosen target, or any device currently playing.
    var barSession: RemoteSession? {
        targetSession ?? sessions.first(where: \.isPlaying)
    }

    /// Connects to the active account's WebSocket (restarting if the account changed).
    func connect(_ client: JellyfinClient?) {
        guard client?.session != self.client?.session || (client != nil && listener == nil) else { return }
        disconnect()
        guard let client else { return }
        self.client = client
        let socket = SessionSocket(client: client, subscribeSessions: Self.isController)
        self.socket = socket
        let events = socket.start()
        listener = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event, client: client)
            }
        }
    }

    func disconnect() {
        listener?.cancel()
        listener = nil
        socket?.stop()
        socket = nil
        client = nil
        sessions = []
        targetSessionID = nil
    }

    func refresh() {
        guard Self.isController, let client else { return }
        Task { [weak self] in
            guard let list = try? await client.controllableSessions() else { return }
            self?.apply(list, from: client)
        }
    }

    func selectTarget(_ session: RemoteSession?) {
        targetSessionID = session?.id
    }

    /// Whether `item` lives on the same server as the active remote control connection.
    func isOnActiveServer(_ item: Item) -> Bool {
        guard let client else { return false }
        guard let itemServer = item.serverID, let activeServer = client.session.serverID else { return true }
        return itemServer == activeServer
    }

    /// Whether `item` lives on the same server as the currently targeted remote session.
    func canPlayRemotely(_ item: Item) -> Bool {
        targetSession != nil && isOnActiveServer(item)
    }

    /// Live playhead estimate between Jellyfin's periodic session snapshots.
    func estimatedPosition(for session: RemoteSession, at now: Date = .now) -> TimeInterval {
        guard session.isPlaying, !session.isPaused else { return session.position }
        let elapsed = max(0, now.timeIntervalSince(updatedAt))
        let estimate = session.position + elapsed
        return session.duration > 0 ? min(session.duration, estimate) : estimate
    }

    // MARK: outbound commands (iOS -> remote device)

    func togglePlayPause(on session: RemoteSession) {
        let command: PlaystateCommand = session.isPaused ? .unpause : .pause
        mutate(session.id) { s in
            if s.playState == nil { s.playState = RemotePlayState() }
            s.playState?.isPaused = (command == .pause)
        }
        send { try await $0.sendPlaystate(command, to: session.id) }
    }

    func stop(on session: RemoteSession) {
        mutate(session.id) { s in
            s.nowPlayingItem = nil
            s.playState = nil
        }
        send { try await $0.sendPlaystate(.stop, to: session.id) }
    }

    func seek(to position: TimeInterval, on session: RemoteSession) {
        let clamped = max(0, session.duration > 0 ? min(position, session.duration) : position)
        mutate(session.id) { s in
            if s.playState == nil { s.playState = RemotePlayState() }
            s.playState?.positionTicks = Int64((clamped * 10_000_000).rounded())
        }
        updatedAt = .now
        send { try await $0.sendPlaystate(.seek, to: session.id, seekPosition: clamped) }
    }

    func skip(by seconds: TimeInterval, on session: RemoteSession) {
        let target = estimatedPosition(for: session) + seconds
        seek(to: target, on: session)
    }

    func play(_ item: Item, from start: TimeInterval? = nil, on session: RemoteSession) {
        let position = start ?? item.userData?.resumePosition
        send {
            try await $0.sendPlay(itemIDs: [item.id], to: session.id, command: .playNow, startPosition: position)
        }
    }

    func setAudioStream(index: Int, on session: RemoteSession) {
        mutate(session.id) { s in
            if s.playState == nil { s.playState = RemotePlayState() }
            s.playState?.audioStreamIndex = index
        }
        send {
            try await $0.sendCommand("SetAudioStreamIndex", arguments: ["Index": "\(index)"], to: session.id)
        }
    }

    func setSubtitleStream(index: Int?, on session: RemoteSession) {
        let wire = index ?? -1
        mutate(session.id) { s in
            if s.playState == nil { s.playState = RemotePlayState() }
            s.playState?.subtitleStreamIndex = wire
        }
        send {
            try await $0.sendCommand("SetSubtitleStreamIndex", arguments: ["Index": "\(wire)"], to: session.id)
        }
    }

    /// Fetches the full item (including `mediaSources` and streams) for a remote session's playing item.
    func fetchItem(_ id: Item.ID) async -> Item? {
        guard let client else { return nil }
        return try? await client.item(id)
    }

    // MARK: inbound events

    private func handle(_ event: SessionSocketEvent, client: JellyfinClient) async {
        switch event {
        case .connected:
            try? await client.reportCapabilities(.videoReceiver)
            if Self.isController, let list = try? await client.controllableSessions() {
                apply(list, from: client)
            }
        case .play(let request):
            guard let id = request.itemIDs.first else { return }
            if let item = try? await client.item(id) {
                onPlay?(item, request.startPosition)
            }
        case .playstate(let command, let seekPosition):
            onPlaystate?(command, seekPosition)
        case .generalCommand(let command):
            onGeneralCommand?(command)
        case .sessions(let list):
            if Self.isController {
                apply(list, from: client)
            }
        }
    }

    private func apply(_ raw: [RemoteSession], from client: JellyfinClient) {
        let selfDeviceID = client.session.device.deviceID
        let serverID = client.session.serverID
        let filtered = raw.compactMap { session -> RemoteSession? in
            guard session.deviceID != selfDeviceID, session.isControllable else { return nil }
            var copy = session
            if copy.nowPlayingItem?.serverID == nil { copy.nowPlayingItem?.serverID = serverID }
            return copy
        }.sorted { a, b in
            if a.isPlaying != b.isPlaying { return a.isPlaying }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
        sessions = filtered
        updatedAt = .now
        if let targetSessionID, !filtered.contains(where: { $0.id == targetSessionID }) {
            self.targetSessionID = nil
        }
    }

    private func mutate(_ id: String, _ change: (inout RemoteSession) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[index])
    }

    private func send(_ action: @escaping @Sendable (JellyfinClient) async throws -> Void) {
        guard let client else { return }
        Task { [weak self] in
            do {
                try await action(client)
                try? await Task.sleep(for: .milliseconds(400))
                self?.refresh()
            } catch {
                self?.error = error.localizedDescription
            }
        }
    }
}
