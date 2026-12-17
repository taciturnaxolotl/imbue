import Foundation
import Testing
@testable import ServerKit

@Suite struct MergedHomeTests {
    func item(_ id: String, server: String, played: Double? = nil) -> Item {
        var item = Item(id: id, name: id, type: .movie, serverID: server)
        if let played { item.userData = UserData(); item.userData?.lastPlayedDate = Date(timeIntervalSince1970: played) }
        return item
    }

    @Test func continueWatchingLeadsWithWhatWasWatchedLast() {
        let a = Home(resume: [item("a1", server: "a", played: 100), item("a2", server: "a", played: 10)], nextUp: [], latest: [], favorites: [])
        let b = Home(resume: [item("b1", server: "b", played: 50), item("b2", server: "b")], nextUp: [], latest: [], favorites: [])
        #expect(Home.merged([a, b]).resume.map(\.id) == ["a1", "b1", "a2", "b2"])
    }

    @Test func nextUpTakesTurnsAndKeepsEachServersOrder() {
        let a = Home(resume: [], nextUp: ["a1", "a2", "a3"].map { item($0, server: "a") }, latest: [], favorites: [])
        let b = Home(resume: [], nextUp: ["b1"].map { item($0, server: "b") }, latest: [], favorites: [])
        #expect(Home.merged([a, b]).nextUp.map(\.id) == ["a1", "b1", "a2", "a3"])
    }

    @Test func sameIdOnTwoServersStaysTwoItems() {
        let a = Home(resume: [], nextUp: [], latest: [], favorites: [item("x", server: "a")])
        let b = Home(resume: [], nextUp: [], latest: [], favorites: [item("x", server: "b")])
        let merged = Home.merged([a, b]).favorites
        #expect(merged.count == 2)
        #expect(Set(merged.map(\.ref)).count == 2)
    }

    @Test func oneHomeIsItself() {
        let a = Home(resume: [item("a1", server: "a")], nextUp: [], latest: [], favorites: [])
        #expect(Home.merged([a]).resume.map(\.id) == ["a1"])
    }
}
