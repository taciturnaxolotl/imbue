import Foundation
import Testing
@testable import ServerKit

@Suite(.serialized) struct ResponseCacheTests {
    let prattle = URL(string: "http://prattle:8096")!
    let friend = URL(string: "https://jf.example.com/jellyfin")!

    @Test func oneServerOfflineLeavesTheOthersLive() {
        ResponseCache.setOffline(true, for: prattle)
        defer { ResponseCache.setOffline(false, for: prattle) }
        #expect(ResponseCache.isOffline(URL(string: "http://PRATTLE:8096/Items")!))
        #expect(!ResponseCache.isOffline(friend))
        #expect(!ResponseCache.isOffline(URL(string: "http://prattle:8920")!), "another port is another server")
    }

    @Test func signingOutOfOneServerKeepsTheOthersAnswers() {
        let a = prattle.appending(path: "UserViews"), b = friend.appending(path: "UserViews")
        ResponseCache.store(Data("a".utf8), for: a, server: prattle)
        ResponseCache.store(Data("b".utf8), for: b, server: friend)
        ResponseCache.clear(server: prattle)
        #expect(ResponseCache.cached(for: a, server: prattle) == nil)
        #expect(ResponseCache.cached(for: b, server: friend) == Data("b".utf8))
        ResponseCache.clear(server: friend)
    }

    @Test func defaultPortsMatchAnExplicitOne() {
        #expect(ResponseCache.key(URL(string: "https://jf.example.com")!) == ResponseCache.key(URL(string: "https://jf.example.com:443/x")!))
    }
}
