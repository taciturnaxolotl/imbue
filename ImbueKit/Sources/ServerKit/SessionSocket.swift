import Foundation

/// Events pushed by Jellyfin over `/socket`.
public enum SessionSocketEvent: Sendable {
    /// Connection opened and ready; a good moment to advertise capabilities.
    case connected
    /// Another client asked this device to start playing one or more items.
    case play(RemotePlayRequest)
    /// Another client sent a transport command (pause, unpause, stop, seek, ...).
    case playstate(PlaystateCommand, seekPosition: TimeInterval?)
    /// Another client sent a general command (audio/subtitle track switch, ...).
    case generalCommand(RemoteGeneralCommand)
    /// Updated list of server sessions (only emitted when `subscribeSessions` is enabled).
    case sessions([RemoteSession])
}

/// Persistent WebSocket client for Jellyfin's `/socket` endpoint with keepalive and reconnect backoff.
public final class SessionSocket: @unchecked Sendable {
    private let client: JellyfinClient
    private let subscribeSessions: Bool
    private var task: Task<Void, Never>?

    public init(client: JellyfinClient, subscribeSessions: Bool = false) {
        self.client = client
        self.subscribeSessions = subscribeSessions
    }

    deinit {
        task?.cancel()
    }

    /// Starts the WebSocket loop and returns a stream of events until `stop()` is called.
    public func start() -> AsyncStream<SessionSocketEvent> {
        stop()
        let (stream, continuation) = AsyncStream<SessionSocketEvent>.makeStream()
        let client = self.client
        let subscribeSessions = self.subscribeSessions
        task = Task {
            await Self.runLoop(client: client, subscribeSessions: subscribeSessions, continuation: continuation)
            continuation.finish()
        }
        return stream
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    // MARK: connection loop

    private static func runLoop(client: JellyfinClient, subscribeSessions: Bool,
                                continuation: AsyncStream<SessionSocketEvent>.Continuation) async {
        var backoff: Double = 1
        while !Task.isCancelled {
            guard let request = socketRequest(for: client.session) else { return }
            let ws = client.transport.urlSession.webSocketTask(with: request)
            ws.resume()
            continuation.yield(.connected)

            if subscribeSessions {
                try? await send(ws, type: "SessionsStart", data: "0,1500")
            }

            let keepAlive = KeepAliveState()
            let heartbeat = Task {
                while !Task.isCancelled {
                    let interval = await keepAlive.interval
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { return }
                    try? await send(ws, type: "KeepAlive")
                }
            }

            var receivedAny = false
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    receivedAny = true
                    backoff = 1
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let raw): data = raw
                    @unknown default: continue
                    }
                    switch parseMessage(data) {
                    case .forceKeepAlive(let seconds):
                        await keepAlive.update(serverSeconds: seconds)
                        try? await send(ws, type: "KeepAlive")
                    case .keepAlive:
                        try? await send(ws, type: "KeepAlive")
                    case .play(let playRequest):
                        continuation.yield(.play(playRequest))
                    case .playstate(let command, let seek):
                        continuation.yield(.playstate(command, seekPosition: seek))
                    case .generalCommand(let command):
                        continuation.yield(.generalCommand(command))
                    case .sessions(let sessions):
                        continuation.yield(.sessions(sessions))
                    case .ignored, nil:
                        break
                    }
                } catch {
                    break
                }
            }

            heartbeat.cancel()
            if subscribeSessions, receivedAny {
                try? await send(ws, type: "SessionsStop")
            }
            ws.cancel(with: .goingAway, reason: nil)
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    private static func send(_ ws: URLSessionWebSocketTask, type: String, data: String? = nil) async throws {
        struct Outgoing: Encodable {
            let messageType: String
            let data: String?
        }
        let payload = try JSON.encoder.encode(Outgoing(messageType: type, data: data))
        try await ws.send(.string(String(decoding: payload, as: UTF8.self)))
    }

    static func socketRequest(for session: Session) -> URLRequest? {
        guard var components = URLComponents(url: session.server.appending(path: "socket"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        case "wss", "ws": break
        default: return nil
        }
        components.queryItems = [
            URLQueryItem(name: "api_key", value: session.accessToken),
            URLQueryItem(name: "deviceId", value: session.device.deviceID),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(session.device.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: wire parsing

    enum ParsedMessage: Equatable {
        case forceKeepAlive(Int)
        case keepAlive
        case play(RemotePlayRequest)
        case playstate(PlaystateCommand, seekPosition: TimeInterval?)
        case generalCommand(RemoteGeneralCommand)
        case sessions([RemoteSession])
        case ignored
    }

    static func parseMessage(_ data: Data) -> ParsedMessage? {
        struct Header: Decodable { let messageType: String }
        guard let header = try? JSON.decoder.decode(Header.self, from: data) else { return nil }
        switch header.messageType {
        case "ForceKeepAlive":
            struct Envelope: Decodable { let data: Int? }
            let seconds = (try? JSON.decoder.decode(Envelope.self, from: data))?.data ?? 60
            return .forceKeepAlive(seconds)
        case "KeepAlive":
            return .keepAlive
        case "Playstate":
            struct Payload: Decodable {
                let command: PlaystateCommand
                let seekPositionTicks: Int64?
            }
            struct Envelope: Decodable { let data: Payload }
            guard let payload = (try? JSON.decoder.decode(Envelope.self, from: data))?.data else { return .ignored }
            return .playstate(payload.command, seekPosition: payload.seekPositionTicks.map(Ticks.seconds))
        case "Play":
            struct Payload: Decodable {
                let itemIds: [String]?
                let startPositionTicks: Int64?
                let playCommand: PlayCommand?
                let mediaSourceID: String?
                let audioStreamIndex: Int?
                let subtitleStreamIndex: Int?
            }
            struct Envelope: Decodable { let data: Payload }
            guard let payload = (try? JSON.decoder.decode(Envelope.self, from: data))?.data,
                  let ids = payload.itemIds, !ids.isEmpty else { return .ignored }
            return .play(RemotePlayRequest(
                itemIDs: ids,
                startPosition: payload.startPositionTicks.map(Ticks.seconds),
                command: payload.playCommand ?? .playNow,
                mediaSourceID: payload.mediaSourceID,
                audioStreamIndex: payload.audioStreamIndex,
                subtitleStreamIndex: payload.subtitleStreamIndex
            ))
        case "GeneralCommand":
            struct Payload: Decodable {
                let name: String
                let arguments: [String: String]?
            }
            struct Envelope: Decodable { let data: Payload }
            guard let payload = (try? JSON.decoder.decode(Envelope.self, from: data))?.data else { return .ignored }
            let rawIndex = payload.arguments?["Index"] ?? payload.arguments?["index"]
            switch payload.name {
            case "SetAudioStreamIndex":
                guard let rawIndex, let index = Int(rawIndex) else { return .ignored }
                return .generalCommand(.setAudioStreamIndex(index))
            case "SetSubtitleStreamIndex":
                guard let rawIndex, let index = Int(rawIndex) else { return .ignored }
                return .generalCommand(.setSubtitleStreamIndex(index))
            default:
                return .ignored
            }
        case "Sessions":
            struct Envelope: Decodable { let data: [RemoteSession] }
            guard let sessions = (try? JSON.decoder.decode(Envelope.self, from: data))?.data else { return .ignored }
            return .sessions(sessions)
        default:
            return .ignored
        }
    }
}

private actor KeepAliveState {
    var interval: Double = 30

    func update(serverSeconds: Int) {
        interval = max(10, min(Double(serverSeconds) / 2, 60))
    }
}
