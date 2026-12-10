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
}

public enum JellyfinError: Error, Sendable, LocalizedError {
    case invalidServerAddress(String)
    case serverNotFound(String)
    /// The credentials or token were refused; the session is no longer usable.
    case unauthorized
    case http(status: Int, body: String)
    case notDirectPlayable(reason: String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerAddress(let address): "\"\(address)\" isn't a server address."
        case .serverNotFound(let address): "No Jellyfin server answered at \"\(address)\"."
        case .unauthorized: "The server didn't accept these credentials."
        case .http(let status, _): "The server answered with an error (\(status))."
        case .notDirectPlayable(let reason): "The server won't direct play this file (\(reason))."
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

    /// A server-relative url made absolute, query kept as Jellyfin wrote it.
    func absolute(_ relative: String) -> URL? {
        if let url = URL(string: relative), url.scheme != nil { return url }
        var root = server.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + (relative.hasPrefix("/") ? relative : "/" + relative))
    }

    /// A server-relative delivery url (subtitles) made absolute. Jellyfin appends the token as
    /// `ApiKey`; it's dropped because the auth header already carries it.
    func resolve(_ deliveryURL: String) -> URL? {
        if let absolute = URL(string: deliveryURL), absolute.scheme != nil { return absolute }
        guard let parsed = URLComponents(string: deliveryURL) else { return nil }
        let query = (parsed.queryItems ?? [])
            .filter { !["apikey", "api_key"].contains($0.name.lowercased()) }
            .reduce(into: [String: String?]()) { $0[$1.name] = $1.value }
        return url(parsed.path, query)
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [String: String?] = [:], body: (any Encodable)? = nil) async throws -> Data {
        var request = URLRequest(url: url(path, query))
        request.httpMethod = method
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSON.encoder.encode(body)
        }
        let (data, response) = try await urlSession.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw JellyfinError.unauthorized }
        guard (200..<300).contains(status) else {
            throw JellyfinError.http(status: status, body: String(decoding: data, as: UTF8.self))
        }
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

extension URL {
    /// Accepts what people type: `prattle:8096`, `jf.example.com/`, `https://host/base`.
    public static func jellyfinServer(_ input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), let scheme = url.scheme, ["http", "https"].contains(scheme), url.host() != nil else {
            throw JellyfinError.invalidServerAddress(input)
        }
        return url
    }

    /// Where a typed address may really be, most likely first. Without a port that means Jellyfin's
    /// defaults (8096 plain, 8920 TLS) as well as a reverse proxy on 443 / 80; without a scheme, both.
    public static func jellyfinCandidates(_ input: String) throws -> [URL] {
        let typed = try jellyfinServer(input)
        let hasScheme = input.contains("://")
        guard typed.port == nil, var parts = URLComponents(url: typed, resolvingAgainstBaseURL: false) else { return [typed] }
        let options: [(scheme: String, port: Int?)] = hasScheme
            ? (typed.scheme == "https" ? [("https", nil), ("https", 8920)] : [("http", 8096), ("http", nil)])
            : [("http", 8096), ("https", nil), ("https", 8920), ("http", nil)]
        return options.compactMap { option in
            parts.scheme = option.scheme
            parts.port = option.port
            return parts.url
        }
    }
}

extension JellyfinClient {
    /// Resolves a typed address to a server that answers as Jellyfin, trying the likely ports at once.
    public static func findServer(_ input: String, device: DeviceIdentity, timeout: TimeInterval = 6) async throws -> DiscoveredServer {
        let candidates = try URL.jellyfinCandidates(input)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        // Settles as soon as every more likely candidate has failed, not when the slowest one times out.
        let best = await withTaskGroup(of: (Int, DiscoveredServer?).self) { group -> DiscoveredServer? in
            for (rank, url) in candidates.enumerated() {
                group.addTask { (rank, try? await DiscoveredServer(address: url, info: publicInfo(at: url, device: device, urlSession: session))) }
            }
            var answers: [Int: DiscoveredServer?] = [:]
            for await (rank, answer) in group {
                answers[rank] = answer
                for rank in candidates.indices {
                    guard let settled = answers[rank] else { break }
                    if let server = settled { group.cancelAll(); return server }
                }
            }
            return nil
        }
        guard let best else { throw JellyfinError.serverNotFound(input) }
        return best
    }
}
