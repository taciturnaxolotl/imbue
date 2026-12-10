import Foundation
import Testing
@testable import ServerKit

@Suite struct ServerDiscoveryTests {
    @Test func scansAPrivateSlash24NearestFirst() {
        let hosts = ServerDiscovery.hostsAround(ip: 0xC0A8_010A, netmask: 0xFFFF_FF00)   // 192.168.1.10/24
        #expect(hosts.count == 253)
        #expect(hosts.prefix(2) == ["192.168.1.9", "192.168.1.11"])
        #expect(!hosts.contains("192.168.1.10"))
        #expect(!hosts.contains("192.168.1.0"))
    }

    @Test func capsLargeSubnetsAndSkipsPublicOrTailnetRanges() {
        #expect(ServerDiscovery.hostsAround(ip: 0x0A00_0005, netmask: 0xFFFF_0000).count == ServerDiscovery.maxHosts)
        #expect(ServerDiscovery.hostsAround(ip: 0x6469_F736, netmask: 0xFFC0_0000).isEmpty)   // 100.105.x (CGNAT / Tailscale)
        #expect(ServerDiscovery.hostsAround(ip: 0x0808_0808, netmask: 0xFFFF_FF00).isEmpty)
    }

    @Test func walksOutwardWithoutEnumeratingASlash8() {
        let hosts = ServerDiscovery.hostsAround(ip: 0x0A00_0001, netmask: 0xFF00_0000)   // 10.0.0.1/8
        #expect(hosts.count == ServerDiscovery.maxHosts)
        #expect(hosts.prefix(3) == ["10.0.0.2", "10.0.0.3", "10.0.0.4"], "nothing below the network address")
        #expect(ServerDiscovery.hostsAround(ip: 0xC0A8_0101, netmask: 0xFFFF_FFFE).isEmpty)   // a /31 has no other hosts
        #expect(ServerDiscovery.hostsAround(ip: 0xC0A8_0101, netmask: 0xFFFF_FFFC) == ["192.168.1.2"])
    }
}

/// `IMBUE_DISCOVER=1 swift test --filter discoversOnThisNetwork` lists what this machine can find.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_DISCOVER"] != nil))
struct LiveDiscoveryTests {
    @Test func discoversOnThisNetwork() async {
        let start = ContinuousClock.now
        for await server in ServerDiscovery.scan(device: DeviceIdentity(device: "tests", deviceID: "discovery", version: "0")) {
            print("found \(server.info.serverName) \(server.info.version) at \(server.address) after \(ContinuousClock.now - start)")
        }
        print("scan finished after \(ContinuousClock.now - start), \(ServerDiscovery.subnetHosts().count) subnet hosts")
    }
}
