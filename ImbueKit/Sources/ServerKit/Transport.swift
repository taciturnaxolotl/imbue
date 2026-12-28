import Foundation

/// Who is talking to the server. Jellyfin keys sessions on `deviceID`, so it must be stable per install.
public struct DeviceIdentity: Codable, Sendable, Hashable {
    public var client: String
    public var device: String
    public var deviceID: String
    public var version: String

    public init(client: String = "imbue", device: String, deviceID: String, version: String) {
        self.client = client
        self.device = device
        self.deviceID = deviceID
        self.version = version
    }

    func authorization(token: String?) -> String {
        var fields = [("Client", client), ("Device", device), ("DeviceId", deviceID), ("Version", version)]
        if let token { fields.append(("Token", token)) }
        // Jellyfin url-decodes every value, so anything beyond the unreserved set is percent-encoded.
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return "MediaBrowser " + fields.map { name, value in
            "\(name)=\"\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")\""
        }.joined(separator: ", ")
    }
}

/// A signed-in user on one server. Everything needed to rebuild a client after relaunch.
public struct Session: Codable, Sendable, Hashable {
    public let server: URL
    public let serverName: String
    public let user: User
    public let accessToken: String
    public let device: DeviceIdentity
    /// The server's own id, which its items carry as `serverID`. Nil in sessions saved before it was kept.
    public var serverID: String?

    public init(server: URL, serverName: String, user: User, accessToken: String, device: DeviceIdentity, serverID: String? = nil) {
        self.server = server
        self.serverName = serverName
        self.user = user
        self.accessToken = accessToken
        self.device = device
        self.serverID = serverID
    }
}

public enum JellyfinError: Error, Sendable, LocalizedError {
    case invalidServerAddress(String)
    case notJellyfin(host: String, reason: String)
    /// The credentials or token were refused; the session is no longer usable.
    case unauthorized
    case http(status: Int, body: String)
    /// The server wouldn't negotiate playback, direct or transcoded.
    case playbackRefused(reason: String)
    /// The server has Quick Connect turned off.
    case quickConnectDisabled
    /// The Quick Connect code ran out (codes last ten minutes) or the server forgot it.
    case quickConnectExpired

    public var errorDescription: String? {
        switch self {
        case .invalidServerAddress(let address): "\"\(address)\" isn't a server address."
        case .notJellyfin(let host, let reason): "\(host) doesn't appear to be a Jellyfin server: \(reason)"
        case .unauthorized: "The server didn't accept these credentials."
        case .http(let status, _): "The server answered with an error (\(status))."
        case .playbackRefused(let reason): "The server won't play this file (\(reason))."
        case .quickConnectDisabled: "Quick Connect is turned off on this server."
        case .quickConnectExpired: "That code has expired or doesn't exist on this server."
        }
    }
}

/// The HTTP layer: one place that builds requests, signs them and decodes Jellyfin's PascalCase JSON.
struct Transport: Sendable {
    let server: URL
    let device: DeviceIdentity
    let token: String?
    let urlSession: URLSession

    var headers: [String: String] { ["Authorization": device.authorization(token: token)] }

    func url(_ path: String, _ query: [String: String?] = [:]) -> URL {
        var components = URLComponents(url: server.appending(path: path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        components.queryItems = items.isEmpty ? nil : items.sorted { $0.name < $1.name }
        return components.url!
    }

    /// A server-relative url Jellyfin handed out, made absolute with its query as written. Without
    /// `keepingToken` the token Jellyfin appends as `ApiKey` is dropped; the auth header carries it.
    func absolute(_ relative: String, keepingToken: Bool) -> URL? {
        if let url = URL(string: relative), url.scheme != nil { return url }
        guard var parts = URLComponents(string: relative.hasPrefix("/") ? relative : "/" + relative),
              var root = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        if !keepingToken {
            let query = parts.percentEncodedQueryItems?.filter { !["apikey", "api_key"].contains($0.name.lowercased()) }
            parts.percentEncodedQueryItems = query?.isEmpty == false ? query : nil
        }
        while root.percentEncodedPath.hasSuffix("/") { root.percentEncodedPath.removeLast() }
        root.percentEncodedPath += parts.percentEncodedPath
        root.percentEncodedQuery = parts.percentEncodedQuery
        return root.url
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil,
              cached: Bool = true) async throws -> Data {
        var request = URLRequest(url: url(path, query))
        request.httpMethod = method
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSON.encoder.encode(body)
        }
        let isRead = cached && method == "GET" && body == nil
        if isRead, ResponseCache.isOffline(server), let cached = ResponseCache.cached(for: request.url!, server: server) { return cached }
        if isRead, ResponseCache.only {
            guard let cached = ResponseCache.cached(for: request.url!, server: server) else { throw URLError(.notConnectedToInternet) }
            return cached
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            // As every other await says it.
            throw CancellationError()
        } catch where isRead && ResponseCache.isUnreachable(error) {
            guard let cached = ResponseCache.cached(for: request.url!, server: server) else { throw error }
            return cached
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw JellyfinError.unauthorized }
        guard (200..<300).contains(status) else {
            throw JellyfinError.http(status: status, body: String(decoding: data, as: UTF8.self))
        }
        if isRead { ResponseCache.store(data, for: request.url!, server: server) }
        return data
    }

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:], as: T.Type = T.self) async throws -> T {
        try JSON.decoder.decode(T.self, from: try await send("GET", path, query: query))
    }

    func post<T: Decodable>(_ path: String, query: [String: String?] = [:], body: some Encodable, as: T.Type = T.self) async throws -> T {
        try JSON.decoder.decode(T.self, from: try await send("POST", path, query: query, body: body))
    }
}

enum JSON {
    /// Jellyfin keys are PascalCase; Swift properties are the same words in camelCase, with
    /// Swift's `ID` / `URL` initialisms (`SeriesId` <-> `seriesID`, `DeliveryUrl` <-> `deliveryURL`).
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            AnyKey(swiftName(path.last!.stringValue))
        }
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            // Jellyfin writes seven fractional digits, which Foundation's ISO 8601 parsers refuse.
            guard let date = try? Date(String(string.prefix(19)) + "Z", strategy: .iso8601) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(string)"))
            }
            return date
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in
            AnyKey(wireName(path.last!.stringValue))
        }
        return encoder
    }()

    private static let initialisms = [(wire: "Id", swift: "ID"), (wire: "Url", swift: "URL")]

    static func swiftName(_ key: String) -> String {
        var name = key.prefix(1).lowercased() + key.dropFirst()
        if let pair = initialisms.first(where: { name.count > $0.wire.count && name.hasSuffix($0.wire) }) {
            name = name.dropLast(pair.wire.count) + pair.swift
        }
        return name
    }

    static func wireName(_ key: String) -> String {
        var name = key.prefix(1).uppercased() + key.dropFirst()
        if let pair = initialisms.first(where: { name.count > $0.swift.count && name.hasSuffix($0.swift) }) {
            name = name.dropLast(pair.swift.count) + pair.wire
        }
        return name
    }

    struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}
