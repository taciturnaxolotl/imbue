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
    public static let port = 8096
    static let names = ["jellyfin", "jellyfin.local", "media", "media.local"]
    static let maxHosts = 512
    static let parallelism = 192

    /// Servers as they answer, each once. Finishes when every candidate has answered or timed out.
    public static func scan(device: DeviceIdentity, timeout: TimeInterval = 1) -> AsyncStream<DiscoveredServer> {
        AsyncStream { continuation in
            let task = Task {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = timeout
                configuration.timeoutIntervalForResource = timeout
                let session = URLSession(configuration: configuration)
                defer { session.invalidateAndCancel() }

                let candidates = names.compactMap { URL(string: "http://\($0):\(port)") }
                    + subnetHosts().compactMap { URL(string: "http://\($0):\(port)") }
                var seen = Set<String>()
                await withTaskGroup(of: DiscoveredServer?.self) { group in
                    var pending = candidates.makeIterator()
                    func next() -> Bool {
                        guard let url = pending.next() else { return false }
                        group.addTask { try? await DiscoveredServer(address: url, info: JellyfinClient.publicInfo(at: url, device: device, urlSession: session)) }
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

    /// The other addresses in `ip`'s subnet, closest to `ip` first, for private ranges only.
    static func hostsAround(ip: UInt32, netmask: UInt32) -> [String] {
        let isPrivate = ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8
        guard isPrivate, netmask != 0 else { return [] }
        let network = ip & netmask
        let size = Int(~netmask)
        guard size > 1 else { return [] }
        let offsets = (1..<size).filter { network + UInt32($0) != ip }
            .sorted { abs(Int(network) + $0 - Int(ip)) < abs(Int(network) + $1 - Int(ip)) }
            .prefix(maxHosts)
        return offsets.map { offset in
            let host = network + UInt32(offset)
            return "\(host >> 24).\(host >> 16 & 0xFF).\(host >> 8 & 0xFF).\(host & 0xFF)"
        }
    }
}
