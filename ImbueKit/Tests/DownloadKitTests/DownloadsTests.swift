import Foundation
import ServerKit
import Testing
@testable import DownloadKit

@MainActor
@Suite struct DownloadsTests {
    let storage: DownloadStorage = {
        let root = URL.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        return DownloadStorage(root: root, index: root.appending(path: "index.json"))
    }()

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

    func store() -> Downloads { Downloads(storage: storage, sessionIdentifier: "imbue-tests-\(UUID().uuidString)") }

    @Test func indexRoundTrips() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var download = try completed("a")
        download.checkpoint = TranscodeCheckpoint(length: 42, nextSequence: 3, tracks: [FMP4.Track(id: 1, timescale: 24000, isVideo: true, end: 99)])
        download.segments = try JSONDecoder().decode([MediaSegment].self, from: Data(#"[{"id":"s","type":"Intro","startTicks":0,"endTicks":10}]"#.utf8))
        let index = DownloadIndex(downloads: [download], unsynced: ["a": .init(position: 12, played: false)], keptSeries: ["show"])
        storage.save(index)
        let loaded = storage.load()
        #expect(loaded.downloads == [download])
        #expect(loaded.unsynced == index.unsynced)
        #expect(loaded.keptSeries == ["show"])
    }

    @Test func loadingMarksPurgedFilesMissingAndRequeuesTranscodes() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        var running = try completed("running")
        running.state = .downloading(progress: 0.4)
        running.plan = DownloadPlan(.medium, source: try source(bitrate: 8_000_000), runtime: 1000, canDownloadOriginal: true)
        storage.save(DownloadIndex(downloads: [try completed("purged"), running]))
        let downloads = store()
        #expect(downloads["purged"]?.state == .missing)
        #expect(downloads["running"]?.state == .queued)
    }

    @Test func playsTheFileWithItsSidecarsFromTheOfflinePosition() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        try storage.makeFolder("a")
        try Data().write(to: storage.file("a", "media.mp4"))
        storage.save(DownloadIndex(downloads: [try completed("a")]))
        let downloads = store()
        downloads.sessionEnded("a", at: 300, reported: false)

        let plan = try #require(downloads.localPlayback(for: Item(id: "a", name: "a", type: .movie)))
        #expect(plan.streamURL == storage.file("a", "media.mp4"))
        #expect(plan.delivery == .directPlay)
        #expect(plan.startPosition == 300)
        #expect(plan.sidecarSubtitles.map(\.url) == [storage.file("a", "subtitle-3.vtt")])
        #expect(plan.audioStream?.index == 1)
        #expect(plan.containerIndex(of: 1) == 1)

        // The position survives a relaunch, both on the item and waiting for the server.
        let saved = storage.load()
        #expect(saved.unsynced["a"] == .init(position: 300, played: false))
        #expect(saved.downloads.first?.item.userData?.resumePosition == 300)
    }

    @Test func watchingToTheEndMarksPlayed() throws {
        defer { try? FileManager.default.removeItem(at: storage.root) }
        storage.save(DownloadIndex(downloads: [try completed("a")]))
        let downloads = store()
        downloads.sessionEnded("a", at: 950, reported: true)
        #expect(downloads["a"]?.isWatched == true)
        #expect(downloads["a"]?.item.userData?.resumePosition == nil)
        #expect(storage.load().unsynced.isEmpty)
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
        #expect(settings.storageLimit == 1000)
        #expect(settings.keptEpisodes == 3)
        #expect(!settings.allowsCellular)
    }
}
