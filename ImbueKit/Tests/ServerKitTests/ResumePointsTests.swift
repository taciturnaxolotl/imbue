import Foundation
import Testing
@testable import ServerKit

@Suite struct ResumePointsTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func film(_ id: String = "f", lastPlayed: Date? = nil) -> Item {
        var item = Item(id: id, name: id, type: .movie)
        item.runTimeTicks = Ticks.ticks(7940)
        item.userData = UserData(playbackPositionTicks: 0, played: false)
        item.userData?.lastPlayedDate = lastPlayed
        return item
    }

    func position(_ points: ResumePoints, _ item: Item, account: String = "a") -> TimeInterval? {
        points.applied(to: item, account: account).userData?.resumePosition
    }

    @Test func keepsAStopTheServerDrops() {
        var points = ResumePoints()
        points.left(film(), at: 291, account: "a", on: now)
        #expect(position(points, film(lastPlayed: now.addingTimeInterval(3))) == 291)
        #expect(position(points, film(), account: "b") == nil)
        #expect(position(points, film("other")) == nil)
    }

    @Test func yieldsToAnythingLaterOnTheServer() {
        var points = ResumePoints()
        points.left(film(), at: 291, account: "a", on: now)
        #expect(position(points, film(lastPlayed: now.addingTimeInterval(600))) == nil)
    }

    @Test func peeksAndFinishesClearIt() {
        for position in [5.0, 7500] {
            var points = ResumePoints()
            points.left(film(), at: 291, account: "a", on: now)
            points.left(film(), at: position, account: "a", on: now)
            #expect(self.position(points, film()) == nil)
        }
    }

    @Test func dropsTheOldestPastItsLimit() {
        var points = ResumePoints()
        for n in 0...ResumePoints.limit {
            points.left(film("\(n)"), at: 100, account: "a", on: now.addingTimeInterval(Double(n)))
        }
        #expect(position(points, film("0")) == nil)
        #expect(position(points, film("1")) == 100)
    }
}
