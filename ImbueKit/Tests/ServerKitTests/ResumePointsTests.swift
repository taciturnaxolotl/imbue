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
        points.watched(film(), to: 291, account: "a", on: now)
        #expect(position(points, film(lastPlayed: now.addingTimeInterval(3))) == 291)
        #expect(position(points, film(), account: "b") == nil)
        #expect(position(points, film("other")) == nil)
    }

    @Test func yieldsToAnythingLaterOnTheServer() {
        var points = ResumePoints()
        points.watched(film(), to: 291, account: "a", on: now)
        #expect(position(points, film(lastPlayed: now.addingTimeInterval(600))) == nil)
    }

    @Test func aPeekClearsIt() {
        var points = ResumePoints()
        points.watched(film(), to: 291, account: "a", on: now)
        points.watched(film(), to: 5, account: "a", on: now)
        #expect(position(points, film()) == nil)
    }

    @Test func aFinishShowsAsWatchedUntilTheServerSaysSo() {
        var points = ResumePoints()
        points.watched(film(), to: 7500, account: "a", on: now)
        let shown = points.applied(to: film(), account: "a")
        #expect(shown.userData?.played == true && shown.userData?.resumePosition == nil)
        #expect(points.unsent(account: "a").map(\.played) == [true])
    }

    /// Jellyfin has answered `Items/{id}` with a spot half an hour older than its lists had.
    @Test func ignoresAnOlderAnswer() {
        var points = ResumePoints()
        points.watched(film(), to: 2591, account: "a", on: now)
        points.sent(points.unsent(account: "a")[0], account: "a")
        var stale = film(lastPlayed: now.addingTimeInterval(-1829))
        stale.userData?.resumePosition = 838
        #expect(position(points, stale) == 2591)
    }

    /// Sent to the TV and watched on there, on a server that dates an item when it starts.
    @Test func yieldsToAnotherDeviceThatTookOver() {
        var points = ResumePoints()
        points.watched(film(), to: 1200, account: "a", on: now)
        var onServer = film(lastPlayed: now.addingTimeInterval(4))
        onServer.userData?.resumePosition = 4800
        #expect(position(points, onServer) == 1200, "the server may not have heard of it yet")
        points.sent(points.unsent(account: "a")[0], account: "a")
        #expect(position(points, onServer) == 4800)
    }

    @Test func yieldsToMarksMadeElsewhere() {
        var points = ResumePoints()
        points.watched(film(), to: 2400, account: "a", on: now)
        var watched = film(lastPlayed: now)
        watched.userData?.played = true
        #expect(position(points, watched) == nil)
        let point = points.unsent(account: "a")[0]
        points.sent(point, account: "a")
        #expect(position(points, film(lastPlayed: nil)) == 2400, "fetched before it was ever watched")
        points.sent(point, dated: true, account: "a")
        #expect(position(points, film(lastPlayed: nil)) == nil, "marking unwatched clears the date")
        #expect(points.applied(to: film(), cached: true, account: "a").userData?.resumePosition == 2400)
        // Rewatching something already watched isn't a mark.
        points.watched(watched, to: 2400, account: "a", on: now)
        #expect(position(points, watched) == 2400)
    }

    @Test func markingAShowForgetsItsEpisodes() {
        var points = ResumePoints()
        var episode = film("e")
        episode.seriesID = "show"
        points.watched(episode, to: 600, account: "a", on: now)
        points.watched(episode, to: 600, account: "b", on: now)
        points.forget(Item(id: "show", name: "show", type: .series), account: "a")
        #expect(points.point(for: "e", account: "a") == nil)
        #expect(points.point(for: "e", account: "b") != nil)
    }

    @Test func aLaterSpotStaysUnsent() {
        var points = ResumePoints()
        points.watched(film(), to: 600, account: "a", on: now)
        let first = points.unsent(account: "a")[0]
        points.watched(film(), to: 900, account: "a", on: now.addingTimeInterval(300))
        points.sent(first, account: "a")
        #expect(points.unsent(account: "a").map(\.position) == [900])
    }

    @Test func aFinishTheServerMissedOutlivesARewatch() {
        var points = ResumePoints()
        points.watched(film(), to: 7500, account: "a", on: now)
        points.watched(film(), to: 5, account: "a", on: now)
        #expect(points.unsent(account: "a").map(\.played) == [true])
        points.watched(film(), to: 120, account: "a", on: now)
        let point = points.unsent(account: "a")[0]
        #expect(SavedProgress(point).played == true && point.position == 120)
    }

    @Test func syncYieldsToADeviceThatTookOverWithinSeconds() throws {
        var points = ResumePoints()
        points.watched(film(), to: 1200, account: "a", on: now)
        var onServer = try #require(film(lastPlayed: now.addingTimeInterval(30)).userData)
        onServer.resumePosition = 4800
        #expect(ResumePoints.outranks(onServer, points.unsent(account: "a")[0]))
        // The same session's last report, by a clock running ahead.
        onServer.resumePosition = 1195
        #expect(!ResumePoints.outranks(onServer, points.unsent(account: "a")[0]))
        onServer.resumePosition = 7100
        points.watched(film(), to: 7500, account: "a", on: now)
        #expect(!ResumePoints.outranks(onServer, points.unsent(account: "a")[0]), "a finish outlasts it")
    }

    @Test func anOwedFinishAloneLeavesTheServersPosition() throws {
        var points = ResumePoints()
        points.watched(film(), to: 7500, account: "a", on: now)
        let body = String(decoding: try JSON.encoder.encode(SavedProgress(points.unsent(account: "a")[0], finishOnly: true)), as: UTF8.self)
        #expect(body == #"{"Played":true}"#)
    }

    @Test func pointsFollowAnAccountsNewID() {
        var points = ResumePoints()
        points.watched(film(), to: 1200, account: "http://x|u", on: now)
        points.rename(account: "http://x|u", to: "srv|u")
        #expect(position(points, film(), account: "srv|u") == 1200)
    }

    @Test func savedProgressNeverUnmarks() throws {
        var points = ResumePoints()
        points.watched(film(), to: 600, account: "a", on: now)
        let body = String(decoding: try JSON.encoder.encode(SavedProgress(points.unsent(account: "a")[0])), as: UTF8.self)
        #expect(!body.contains("Played\":"))
        #expect(body.contains("1970-01-12T13:46:40Z"))
    }

    @Test func dropsTheOldestPastItsLimit() {
        var points = ResumePoints()
        for n in 0...ResumePoints.limit {
            points.watched(film("\(n)"), to: 100, account: "a", on: now.addingTimeInterval(Double(n)))
        }
        #expect(position(points, film("0")) == nil)
        #expect(position(points, film("1")) == 100)
    }
}
