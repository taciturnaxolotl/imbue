import Foundation
import Testing
@testable import ServerKit

struct FindServerTests {
    @Test func preferAServerThatAnsweredOverOneThatDidnt() {
        let errors: [any Error] = [URLError(.timedOut), JellyfinError.http(status: 404, body: ""), URLError(.cannotConnectToHost)]
        #expect(ServerDiscovery.failureReason(errors) == "HTTP 404")
    }

    @Test func namesConnectionFailuresBriefly() {
        #expect(ServerDiscovery.failureReason([URLError(.cannotConnectToHost), URLError(.timedOut)]) == "connection refused")
        #expect(ServerDiscovery.failureReason([URLError(.cannotFindHost)]) == "host not found")
        #expect(ServerDiscovery.failureReason([]) == "no answer")
    }

    @Test func describesTheHost() {
        let error = JellyfinError.notJellyfin(host: "example.com", reason: "HTTP 404")
        #expect(error.localizedDescription == "example.com doesn't appear to be a Jellyfin server: HTTP 404")
    }
}
