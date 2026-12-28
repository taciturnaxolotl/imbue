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

    /// How long a new socket gets to say something. The server speaks first, as soon as it accepts one.
    private static let connectLimit: Double = 15
    /// How often a quiet socket is checked on, and how long it gets to answer after the app was suspended.
    private static let checkInterval: Double = 5
    /// Only backs up the silence limit, so it sits above the longest one: URLSession drops a socket idle this long.
    static let idleTimeout: TimeInterval = 180

    private static func runLoop(client: JellyfinClient, subscribeSessions: Bool,
                                continuation: AsyncStream<SessionSocketEvent>.Continuation) async {
        // Its own session: the client's gives up after a few idle seconds, less than the time between heartbeats.
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = idleTimeout
        let urlSession = URLSession(configuration: configuration)
        defer { urlSession.finishTasksAndInvalidate() }

        var backoff: Double = 1
        while !Task.isCancelled {
            guard var request = socketRequest(for: client.session) else { return }
            request.timeoutInterval = idleTimeout
            let ws = urlSession.webSocketTask(with: request)
            ws.resume()
            continuation.yield(.connected)

            let opened = ContinuousClock.now
            // `receive()` doesn't notice cancellation, so closing the socket is what ends it.
            await withTaskCancellationHandler {
                await listen(on: ws, subscribeSessions: subscribeSessions, continuation: continuation)
            } onCancel: {
                ws.cancel()
            }
            ws.cancel()
            guard !Task.isCancelled else { return }
            // One that lasted was a real connection; a server that hangs up at once is left alone for longer each time.
            if ContinuousClock.now - opened > .seconds(30) { backoff = 1 }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    /// Passes on what the server sends until the socket closes or goes quiet.
    private static func listen(on ws: URLSessionWebSocketTask, subscribeSessions: Bool,
                               continuation: AsyncStream<SessionSocketEvent>.Continuation) async {
        var interval: Double = 30
        var heartbeat = startHeartbeat(on: ws, every: interval)
        let silence = Silence(limit: connectLimit)
        // Every heartbeat is answered, so a socket quiet for longer than a couple of them is dead.
        let watchdog = Task {
            while await silence.deadline > ContinuousClock.now {
                let wake = ContinuousClock.now + .seconds(checkInterval)
                guard (try? await Task.sleep(until: wake, clock: .continuous)) != nil else { return }
                // Waking this late means the app was suspended, which often kills the socket: ask, and don't wait long.
                if ContinuousClock.now > wake + .seconds(checkInterval) {
                    await silence.shorten(to: checkInterval)
                    Task { try? await send(ws, type: "KeepAlive") }
                }
            }
            ws.cancel()
        }
        defer {
            heartbeat.cancel()
            watchdog.cancel()
        }

        if subscribeSessions {
            try? await send(ws, type: "SessionsStart", data: "0,1500")
        }

        while !Task.isCancelled, let message = try? await ws.receive() {
            await silence.broken(limit: silenceLimit(interval: interval))
            let data: Data
            switch message {
            case .string(let text): data = Data(text.utf8)
            case .data(let raw): data = raw
            @unknown default: continue
            }
            switch parseMessage(data) {
            case .forceKeepAlive(let seconds):
                interval = heartbeatInterval(serverSeconds: seconds)
                heartbeat.cancel()
                heartbeat = startHeartbeat(on: ws, every: interval)
                try? await send(ws, type: "KeepAlive")
            case .play(let playRequest):
                continuation.yield(.play(playRequest))
            case .playstate(let command, let seek):
                continuation.yield(.playstate(command, seekPosition: seek))
            case .generalCommand(let command):
                continuation.yield(.generalCommand(command))
            case .sessions(let sessions):
                continuation.yield(.sessions(sessions))
            // A KeepAlive is the server's answer to ours; answering it back would go on forever.
            case .keepAlive, .ignored, nil:
                break
            }
        }
    }

    private static func startHeartbeat(on ws: URLSessionWebSocketTask, every interval: Double) -> Task<Void, Never> {
        Task {
            while (try? await Task.sleep(for: .seconds(interval))) != nil {
                try? await send(ws, type: "KeepAlive")
            }
        }
    }

    /// Twice within the time the server allows between keepalives.
    static func heartbeatInterval(serverSeconds: Int) -> Double {
        max(10, min(Double(serverSeconds) / 2, 60))
    }

    static func silenceLimit(interval: Double) -> Double { interval * 2.5 }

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
                startPosition: payload.startPositionTicks.map(Ticks.seconds) ?? 0,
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

/// When a quiet socket counts as dead, on a clock that runs on while the app is suspended.
private actor Silence {
    private(set) var deadline: ContinuousClock.Instant

    init(limit: Double) {
        deadline = ContinuousClock.now + .seconds(limit)
    }

    func broken(limit: Double) {
        deadline = ContinuousClock.now + .seconds(limit)
    }

    func shorten(to limit: Double) {
        deadline = min(deadline, ContinuousClock.now + .seconds(limit))
    }
}
