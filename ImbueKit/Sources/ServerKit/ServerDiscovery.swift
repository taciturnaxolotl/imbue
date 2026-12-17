import Darwin
import Foundation

public struct DiscoveredServer: Sendable, Hashable, Identifiable {
    public let address: URL
    public let info: ServerInfo
    public var id: String { info.id }
}

/// Finds Jellyfin servers without the multicast entitlement iOS demands for broadcast discovery:
/// asks every address on the local IPv4 subnets for its public info on Jellyfin's default port,
/// plus a few names the network's own DNS (including Tailscale's MagicDNS) may resolve.
public enum ServerDiscovery {
    static let port = 8096
    static let names = ["jellyfin", "jellyfin.local", "media", "media.local"]
    static let maxHosts = 512
    static let parallelism = 192

    /// Resolves a typed address to a server that answers as Jellyfin, trying the likely ports at once.
    public static func find(_ input: String, device: DeviceIdentity, timeout: TimeInterval = 6) async throws -> DiscoveredServer {
        let candidates = try URL.jellyfinCandidates(input)
        let session = ephemeralSession(timeout: timeout)
        defer { session.invalidateAndCancel() }

        // Settles as soon as every more likely candidate has failed, not when the slowest one times out.
        let answers = await withTaskGroup(of: (Int, Result<DiscoveredServer, any Error>).self) { group in
            for (rank, url) in candidates.enumerated() {
                group.addTask { (rank, await Result { try await identify(url, device: device, session: session) }) }
            }
            var answers: [Int: Result<DiscoveredServer, any Error>] = [:]
            for await (rank, answer) in group {
                answers[rank] = answer
                for rank in candidates.indices {
                    guard let settled = answers[rank] else { break }
                    if case .success = settled { group.cancelAll(); return [settled] }
                }
            }
            return candidates.indices.compactMap { answers[$0] }
        }
        if case .success(let server) = answers.first { return server }
        let errors = answers.compactMap { if case .failure(let error) = $0 { error } else { nil } }
        throw JellyfinError.notJellyfin(host: candidates.first?.host() ?? input, reason: failureReason(errors))
    }

    /// Servers as they answer, each once. Finishes when every candidate has answered or timed out.
    public static func scan(device: DeviceIdentity, timeout: TimeInterval = 1) -> AsyncStream<DiscoveredServer> {
        AsyncStream { continuation in
            let task = Task {
                let session = ephemeralSession(timeout: timeout)
                defer { session.invalidateAndCancel() }

                let candidates = (names + subnetHosts()).compactMap { URL(string: "http://\($0):\(port)") }
                var seen = Set<String>()
                await withTaskGroup(of: DiscoveredServer?.self) { group in
                    var pending = candidates.makeIterator()
                    func next() -> Bool {
                        guard let url = pending.next() else { return false }
                        group.addTask { await probe(url, device: device, session: session) }
                        return true
                    }
                    for _ in 0..<parallelism where !next() { break }
                    for await found in group {
                        if let found, seen.insert(found.id).inserted { continuation.yield(found) }
                        _ = next()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The server at `url`, if it answers as Jellyfin.
    static func probe(_ url: URL, device: DeviceIdentity, session: URLSession) async -> DiscoveredServer? {
        try? await identify(url, device: device, session: session)
    }

    static func identify(_ url: URL, device: DeviceIdentity, session: URLSession) async throws -> DiscoveredServer {
        let transport = Transport(server: url, device: device, token: nil, urlSession: session)
        return DiscoveredServer(address: url, info: try await transport.get("System/Info/Public", as: ServerInfo.self))
    }

    /// The most telling failure in a few words: a server that answered beats one that didn't.
    static func failureReason(_ errors: [any Error]) -> String {
        let answered = errors.first { $0 is DecodingError || $0 is JellyfinError }
        return switch answered ?? errors.first {
        case JellyfinError.http(let status, _)?: "HTTP \(status)"
        case JellyfinError.unauthorized?: "HTTP 401"
        case is DecodingError: "not a Jellyfin response"
        case let error as URLError:
            switch error.code {
            case .cannotFindHost, .dnsLookupFailed: "host not found"
            case .cannotConnectToHost: "connection refused"
            case .timedOut: "timed out"
            case .notConnectedToInternet, .networkConnectionLost: "no network connection"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: "TLS failed"
            case .appTransportSecurityRequiresSecureConnection: "blocked by App Transport Security"
            default: error.localizedDescription
            }
        case let error?: error.localizedDescription
        case nil: "no answer"
        }
    }

    /// A throwaway session that gives up after `timeout`, so a silent address doesn't hold a search up.
    static func ephemeralSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }

    /// Every host address on the device's Wi-Fi / Ethernet IPv4 networks, nearest first, capped so a /16
    /// doesn't mean 65k requests. Cellular, VPN and virtual bridges are skipped: nothing to find there.
    static func subnetHosts() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var hosts: [String] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard String(cString: entry.ifa_name).hasPrefix("en"), let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), let mask = entry.ifa_netmask,
                  entry.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            hosts += hostsAround(ip: ip, netmask: netmask)
        }
        return hosts
    }

    /// Up to `maxHosts` other addresses in `ip`'s subnet, walking outward from `ip`, for private ranges only.
    static func hostsAround(ip: UInt32, netmask: UInt32) -> [String] {
        let isPrivate = ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8
        guard isPrivate, netmask != 0 else { return [] }
        let first = Int64(ip & netmask) + 1, last = Int64(ip | ~netmask) - 1, ip = Int64(ip)
        guard first <= last else { return [] }
        var hosts: [String] = []
        var distance: Int64 = 1
        while hosts.count < maxHosts, ip - distance >= first || ip + distance <= last {
            for host in [ip - distance, ip + distance] where (first...last).contains(host) && hosts.count < maxHosts {
                hosts.append("\(host >> 24).\(host >> 16 & 0xFF).\(host >> 8 & 0xFF).\(host & 0xFF)")
            }
            distance += 1
        }
        return hosts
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
        guard !(hasScheme && typed.port != nil), var parts = URLComponents(url: typed, resolvingAgainstBaseURL: false) else { return [typed] }
        let options: [(scheme: String, port: Int?)] = if let port = typed.port {
            [("http", port), ("https", port)]
        } else if hasScheme {
            typed.scheme == "https" ? [("https", nil), ("https", 8920)] : [("http", 8096), ("http", nil)]
        } else {
            [("http", 8096), ("https", nil), ("https", 8920), ("http", nil)]
        }
        return options.compactMap { option in
            parts.scheme = option.scheme
            parts.port = option.port
            return parts.url
        }
    }
}
