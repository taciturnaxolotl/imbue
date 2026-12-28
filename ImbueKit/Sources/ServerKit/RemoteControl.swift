import Foundation

/// Capabilities this client advertises to Jellyfin so other devices can control it.
public struct ClientCapabilities: Encodable, Sendable, Equatable {
    public var playableMediaTypes: [String]
    public var supportedCommands: [String]
    public var supportsMediaControl: Bool
    public var supportsPersistentIdentifier: Bool

    public init(playableMediaTypes: [String] = ["Video"],
                supportedCommands: [String] = [],
                supportsMediaControl: Bool = true,
                supportsPersistentIdentifier: Bool = true) {
        self.playableMediaTypes = playableMediaTypes
        self.supportedCommands = supportedCommands
        self.supportsMediaControl = supportsMediaControl
        self.supportsPersistentIdentifier = supportsPersistentIdentifier
    }

    public static let videoReceiver = ClientCapabilities(
        playableMediaTypes: ["Video"],
        supportedCommands: [
            "SetAudioStreamIndex",
            "SetSubtitleStreamIndex",
        ],
        supportsMediaControl: true,
        supportsPersistentIdentifier: true
    )
}

/// Playback transport commands sent to or received from a remote Jellyfin session.
public enum PlaystateCommand: String, Codable, Sendable, Hashable {
    case stop = "Stop"
    case pause = "Pause"
    case unpause = "Unpause"
    case playPause = "PlayPause"
    case seek = "Seek"
    case rewind = "Rewind"
    case fastForward = "FastForward"
    case nextTrack = "NextTrack"
    case previousTrack = "PreviousTrack"
}

/// How a remote session should handle items sent to it.
public enum PlayCommand: String, Codable, Sendable, Hashable {
    case playNow = "PlayNow"
    case playNext = "PlayNext"
    case playLast = "PlayLast"
}

/// Live playback state inside a Jellyfin session snapshot.
public struct RemotePlayState: Codable, Sendable, Hashable {
    public var positionTicks: Int64?
    public var canSeek: Bool?
    public var isPaused: Bool?
    public var isMuted: Bool?
    public var volumeLevel: Int?
    public var audioStreamIndex: Int?
    public var subtitleStreamIndex: Int?
    public var mediaSourceID: String?
    public var playMethod: String?

    public init(positionTicks: Int64? = nil, canSeek: Bool? = nil, isPaused: Bool? = nil, isMuted: Bool? = nil,
                volumeLevel: Int? = nil, audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil,
                mediaSourceID: String? = nil, playMethod: String? = nil) {
        self.positionTicks = positionTicks
        self.canSeek = canSeek
        self.isPaused = isPaused
        self.isMuted = isMuted
        self.volumeLevel = volumeLevel
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
        self.mediaSourceID = mediaSourceID
        self.playMethod = playMethod
    }

    public var position: TimeInterval? {
        get { positionTicks.map(Ticks.seconds) }
        set { positionTicks = newValue.map(Ticks.ticks) }
    }
}

/// Another signed-in client reported by Jellyfin's `/Sessions` endpoint or WebSocket feed.
public struct RemoteSession: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var userID: String?
    public var userName: String?
    public var client: String?
    public var deviceID: String?
    public var deviceName: String?
    public var supportsMediaControl: Bool?
    public var supportsRemoteControl: Bool?
    public var playableMediaTypes: [String]?
    public var nowPlayingItem: Item?
    public var playState: RemotePlayState?
    public var lastActivityDate: Date?
    public var isActive: Bool?

    public init(id: String, userID: String? = nil, userName: String? = nil, client: String? = nil,
                deviceID: String? = nil, deviceName: String? = nil, supportsMediaControl: Bool? = nil,
                supportsRemoteControl: Bool? = nil, playableMediaTypes: [String]? = nil,
                nowPlayingItem: Item? = nil, playState: RemotePlayState? = nil,
                lastActivityDate: Date? = nil, isActive: Bool? = nil) {
        self.id = id
        self.userID = userID
        self.userName = userName
        self.client = client
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.supportsMediaControl = supportsMediaControl
        self.supportsRemoteControl = supportsRemoteControl
        self.playableMediaTypes = playableMediaTypes
        self.nowPlayingItem = nowPlayingItem
        self.playState = playState
        self.lastActivityDate = lastActivityDate
        self.isActive = isActive
    }

    public var isControllable: Bool {
        (supportsRemoteControl ?? false) || (supportsMediaControl ?? false)
    }

    public var isPlaying: Bool { nowPlayingItem != nil }

    public var isPaused: Bool { playState?.isPaused ?? false }

    public var canSeek: Bool { playState?.canSeek ?? true }

    public var position: TimeInterval { playState?.position ?? 0 }

    public var duration: TimeInterval { nowPlayingItem?.runtime ?? 0 }

    /// The name shown in device pickers and remote bars.
    public var displayName: String {
        if let deviceName, !deviceName.isEmpty { return deviceName }
        if let client, !client.isEmpty { return client }
        return "Device"
    }
}

/// A remote `Play` command received over Jellyfin's WebSocket.
public struct RemotePlayRequest: Sendable, Hashable {
    public let itemIDs: [Item.ID]
    /// Jellyfin's clients leave it out to mean the beginning; a resume always says where.
    public let startPosition: TimeInterval
    public let command: PlayCommand
    public let mediaSourceID: String?
    public let audioStreamIndex: Int?
    public let subtitleStreamIndex: Int?

    public init(itemIDs: [Item.ID], startPosition: TimeInterval = 0, command: PlayCommand = .playNow,
                mediaSourceID: String? = nil, audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil) {
        self.itemIDs = itemIDs
        self.startPosition = startPosition
        self.command = command
        self.mediaSourceID = mediaSourceID
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }
}

/// A general command received over Jellyfin's WebSocket (`MessageType: "GeneralCommand"`).
public enum RemoteGeneralCommand: Sendable, Hashable {
    case setAudioStreamIndex(Int)
    case setSubtitleStreamIndex(Int)
}

extension JellyfinClient {
    /// Tells the server what remote commands this device accepts.
    public func reportCapabilities(_ capabilities: ClientCapabilities = .videoReceiver) async throws {
        try await transport.send("POST", "Sessions/Capabilities/Full", body: capabilities)
    }

    /// Active sessions this user is allowed to control, excluding nothing (callers filter out their own device).
    public func controllableSessions() async throws -> [RemoteSession] {
        let data = try await transport.send("GET", "Sessions", query: ["controllableByUserId": session.user.id], cached: false)
        return try JSON.decoder.decode([RemoteSession].self, from: data)
    }

    /// Sends a transport command (pause, unpause, playPause, stop, seek, etc.) to a remote session.
    public func sendPlaystate(_ command: PlaystateCommand, to sessionID: String, seekPosition: TimeInterval? = nil) async throws {
        let ticks = seekPosition.map { String(Ticks.ticks(max(0, $0))) }
        try await transport.send("POST", "Sessions/\(sessionID)/Playing/\(command.rawValue)",
                                 query: ["seekPositionTicks": ticks])
    }

    /// Tells a remote session to play one or more items, optionally from a specific position in seconds.
    public func sendPlay(itemIDs: [Item.ID], to sessionID: String, command: PlayCommand = .playNow,
                         startPosition: TimeInterval? = nil) async throws {
        let ticks = startPosition.map { String(Ticks.ticks(max(0, $0))) }
        try await transport.send("POST", "Sessions/\(sessionID)/Playing", query: [
            "playCommand": command.rawValue,
            "itemIds": itemIDs.joined(separator: ","),
            "startPositionTicks": ticks,
        ])
    }

    /// Sends a Jellyfin `GeneralCommand` (such as `SetAudioStreamIndex` or `SetSubtitleStreamIndex`) to a session.
    public func sendCommand(_ name: String, arguments: [String: String] = [:], to sessionID: String) async throws {
        struct Body: Encodable {
            let name: String
            let arguments: [String: String]
        }
        try await transport.send("POST", "Sessions/\(sessionID)/Command", body: Body(name: name, arguments: arguments))
    }
}
