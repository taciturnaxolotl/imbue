import Foundation
import ServerKit
import Testing
@testable import DownloadKit

@MainActor
@Suite struct DownloadsTests {
    static let gb: Int64 = 1_000_000_000

    let storage = Self.storage(available: 100 * gb, capacity: 500 * gb)

    static func storage(available: Int64, capacity: Int64) -> DownloadStorage {
        let root = URL.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        return DownloadStorage(root: root, index: root.appending(path: "index.json")) { .init(available: available, capacity: capacity) }
    }

    func completed(_ id: String, runtime: TimeInterval = 1000) throws -> Download {
        var item = Item(id: id, name: id, type: .movie)
        item.runTimeTicks = Int64(runtime * 10_000_000)
        var download = Download(item: item, quality: .medium, audio: nil, burnInSubtitle: nil)
        let original = try source(bitrate: 1_000_000)
        download.plan = DownloadPlan(.medium, source: original, runtime: runtime, canDownloadOriginal: true)
        download.mediaSource = original.transcodedFile(audio: 1, codec: "aac", channels: 2, subtitles: [3])
        download.fileName = "media.mp4"
        download.sidecars = [Download.Sidecar(streamIndex: 2, file: "subtitle-3.vtt", name: "English", language: "eng")]
        download.state = .completed
        return download
    }

    func store(_ storage: DownloadStorage? = nil) -> Downloads {
        Downloads(storage: storage ?? self.storage, sessionIdentifier: "imbue-tests-\(UUID().uuidString)")
    }

    @Test func indexRoundTrips() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var download = try completed("a")
        download.transcode = try SegmentedTranscode(playlist: SegmentedTranscodeTests.playlist)
        download.segments = try JSONDecoder().decode([MediaSegment].self, from: Data(#"[{"id":"s","type":"Intro","startTicks":0,"endTicks":10}]"#.utf8))
        let index = DownloadIndex(downloads: [download], keptSeries: ["show"])
        storage.save(index)
        let loaded = try #require(storage.load())
        #expect(loaded.downloads == [download])
        #expect(loaded.keptSeries == ["show"])
    }

    @Test func loadingMarksPurgedFilesMissingAndRestartsTranscodesBegunWhole() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let transcodePlan = DownloadPlan(.medium, source: try source(bitrate: 8_000_000), runtime: 1000, canDownloadOriginal: true)
        var whole = try completed("whole")
        whole.state = .paused
        whole.plan = transcodePlan
        var segmented = try completed("segmented")
        segmented.state = .paused
        segmented.plan = transcodePlan
        segmented.transcode = try SegmentedTranscode(playlist: SegmentedTranscodeTests.playlist)
        storage.save(DownloadIndex(downloads: [try completed("purged"), whole, segmented]))
        let downloads = store()
        #expect(downloads["purged"]?.state == .missing)
        #expect(downloads["whole"]?.plan == nil)
        #expect(downloads["segmented"]?.plan != nil)
    }

    @Test func downloadsFromBeforeServersWereRecordedJoinTheOnlyAccount() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var known = try completed("known")
        known.item.serverID = "other"
        storage.save(DownloadIndex(downloads: [try completed("legacy"), known]))
        let downloads = store()
        let session = try JSONDecoder().decode(Session.self, from: Data(#"""
            { "server": "http://prattle:8096", "serverName": "prattle", "user": { "id": "u", "name": "u" }, "accessToken": "t",
              "device": { "client": "imbue", "device": "d", "deviceID": "d", "version": "1" }, "serverID": "srv" }
            """#.utf8))
        let client = JellyfinClient(session: session)
        downloads.connect([client], active: client)
        #expect(downloads["legacy"]?.item.serverID == "srv")
        #expect(downloads["known"]?.item.serverID == "other")
        #expect(storage.load()?.downloads.first { $0.id == "legacy" }?.item.serverID == "srv")
    }

    @Test func reportsBytesAndTimeLeft() throws {
        var download = try completed("a")
        download.state = .downloading(progress: 0)
        download.transcode = try SegmentedTranscode(playlist: SegmentedTranscodeTests.playlist)
        download.transcode?.landed(0, bytes: 1000)
        download.transcode?.landed(1, bytes: 6_000_000)
        download.inFlightBytes = 500_000
        #expect(download.bytesReceived == 6_501_000)
        #expect(download.expectedBytes == download.transcode?.expectedBytes)
        #expect(download.timeRemaining == nil)
        download.averageBytesPerSecond = 1_000_000
        let left = try #require(download.timeRemaining)
        #expect(abs(left - Double(download.expectedBytes! - 6_501_000) / 1_000_000) < 0.001)
        download.state = .completed
        download.bytesOnDisk = 12_000_000
        #expect(download.bytesReceived == 12_000_000 && download.expectedBytes == 12_000_000)
    }

    @Test func fitsAndPicksTheBestQualityThatFits() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        // 10 GB free on a 64 GB device keeps 6.4 GB back: 3.6 GB to spend.
        let downloads = store(Self.storage(available: 10 * Self.gb, capacity: 64 * Self.gb))
        #expect(downloads.availableCapacity == 10 * Self.gb)
        #expect(downloads.effectiveLimit == 3_600_000_000)
        #expect(downloads.fits(3_600_000_000))
        #expect(!downloads.fits(3_600_000_001))

        // Two hours: high is about 5.5 GB, medium 2.8 GB.
        var movie = Item(id: "m", name: "m", type: .movie)
        movie.runTimeTicks = 7200 * 10_000_000
        #expect(downloads.largestQualityThatFits(movie) == .medium)
        movie.runTimeTicks = 600 * 10_000_000
        movie.mediaSources = [try source(bitrate: 1_000_000)]
        #expect(downloads.largestQualityThatFits(movie) == .high)
    }

    @Test func playsTheFileWithItsSidecarsFromTheOfflinePosition() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        try storage.makeFolder("a")
        try Data().write(to: storage.file("a", "media.mp4"))
        storage.save(DownloadIndex(downloads: [try completed("a")]))
        let downloads = store()
        var left = Item(id: "a", name: "a", type: .movie)
        left.userData = UserData(playbackPositionTicks: 3_000_000_000)
        downloads.watched(left)

        let plan = try #require(downloads.localPlayback(for: Item(id: "a", name: "a", type: .movie)))
        #expect(plan.streamURL == storage.file("a", "media.mp4"))
        #expect(plan.delivery == .directPlay)
        #expect(plan.startPosition == 300)
        #expect(plan.sidecarSubtitles.map(\.url) == [storage.file("a", "subtitle-3.vtt")])
        #expect(plan.audioStream?.index == 1)
        #expect(plan.containerIndex(of: 1) == 1)

        left.userData?.resumePosition = 500
        #expect(downloads.localPlayback(for: left)?.startPosition == 500)
        #expect(downloads.localPlayback(for: left, from: 0)?.startPosition == 0)
        #expect(storage.load()?.downloads.first?.item.userData?.resumePosition == 300)
    }

    @Test func markingAShowMarksItsDownloads() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var one = try completed("e1")
        one.item.seriesID = "show"
        storage.save(DownloadIndex(downloads: [one, try completed("film")]))
        let downloads = store()
        downloads.mark(Item(id: "show", name: "show", type: .series), played: true)
        #expect(downloads["e1"]?.isWatched == true)
        #expect(downloads["film"]?.isWatched == false)
        downloads.mark(one.item, played: false)
        #expect(downloads["e1"]?.isWatched == false)
    }

    @Test func oneBadEntryCostsOnlyItself() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        storage.save(DownloadIndex(downloads: [try completed("a"), try completed("b")], keptSeries: ["show"]))
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: storage.index)) as? [String: Any])
        json["downloads"] = [["what": "is this"]] + (json["downloads"] as? [Any] ?? [])
        try JSONSerialization.data(withJSONObject: json).write(to: storage.index)
        #expect(storage.load()?.downloads.map(\.id) == ["a", "b"])
        #expect(storage.load()?.keptSeries == ["show"])
    }

    @Test func anIndexThatMakesNoSenseIsSetAside() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        storage.save(DownloadIndex())
        try Data("garbage".utf8).write(to: storage.index)
        #expect(storage.load()?.downloads.isEmpty == true)
        #expect(try Data(contentsOf: storage.root.appending(path: "index.unreadable.json")) == Data("garbage".utf8))
    }

    func episode(_ id: String, number: Int, runtime: TimeInterval = 1000) -> Item {
        var item = Item(id: id, name: id, type: .episode)
        item.parentIndexNumber = 1
        item.indexNumber = number
        item.runTimeTicks = Int64(runtime * 10_000_000)
        return item
    }

    @Test func seasonDownloadQueuesOnlyWhatIsMissingInAiringOrder() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var done = try completed("e1")
        done.item = episode("e1", number: 1)
        try storage.makeFolder("e1")
        try Data().write(to: storage.file("e1", "media.mp4"))
        storage.save(DownloadIndex(downloads: [done]))
        let downloads = store()
        let season = [episode("e3", number: 3), episode("e1", number: 1), episode("e2", number: 2)]
        #expect(downloads.state(of: season) == SeasonDownloadState(total: 3, completed: 1, pending: 0, fraction: 1.0 / 3))

        downloads.download(season, quality: .travel)
        #expect(downloads.downloads.map(\.id) == ["e1", "e2", "e3"])
        #expect(downloads["e1"]?.quality == .medium)
        #expect(downloads["e3"]?.quality == .travel)
        let state = downloads.state(of: season)
        #expect(state.pending == 2 && state.remaining == 0 && !state.isComplete)

        downloads.delete(season.map(\.id))
        #expect(downloads.downloads.isEmpty)
        #expect(downloads.state(of: season).isEmpty)
    }

    @Test func seasonDownloadStopsAtTheFirstEpisodeThatWontFit() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        // 3.6 GB to spend, and medium hours of about 1.4 GB each.
        let downloads = store(Self.storage(available: 10 * Self.gb, capacity: 64 * Self.gb))
        let season = (1...4).map { episode("e\($0)", number: $0, runtime: 3600) }
        downloads.download(season, quality: .medium)
        #expect(downloads.downloads.map(\.id) == ["e1", "e2"])
        #expect(downloads.lastSkippedForSpace == 2)
        downloads.download(season, quality: .travel)
        #expect(downloads.lastSkippedForSpace == 1)
        #expect(downloads.downloads.map(\.id) == ["e1", "e2", "e3"])
    }

    @Test func seasonEstimateCountsOnlyWhatIsMissing() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var done = try completed("e1")
        done.item = episode("e1", number: 1)
        storage.save(DownloadIndex(downloads: [done]))
        let downloads = store()
        var sized = episode("e3", number: 3)
        sized.mediaSources = [try source(bitrate: 20_000_000)]
        let season = [episode("e1", number: 1), episode("e2", number: 2, runtime: 3600), sized]

        // Medium is 3 Mb/s video and 128 kb/s audio; an hour of it, plus the planned transcode of e3.
        let hour = Int64(3_128_000.0 * 3600 / 8)
        let planned = try #require(downloads.plan(for: sized, quality: .medium)?.estimatedBytes)
        #expect(downloads.estimatedBytes(of: season, quality: .medium) == hour + planned)
        #expect(downloads.estimatedBytes(of: season, quality: .original) == nil)
        #expect(downloads.estimatedBytes(of: [season[0]], quality: .original) == 0)
    }

    @Test func settingsKeepSavedValuesOverNewDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "DownloadSettingsTests"))
        defer { defaults.removePersistentDomain(forName: "DownloadSettingsTests") }
        defaults.set(Data(#"{"quality":"travel","storageLimit":1000}"#.utf8), forKey: DownloadSettings.defaultsKey)
        let settings = DownloadSettings.load(from: defaults)
        #expect(settings.quality == .travel)
        #expect(settings.storageLimit == .gigabytes(1))
        #expect(settings.keptEpisodes == 3)
        #expect(!settings.allowsCellular)
    }
}
