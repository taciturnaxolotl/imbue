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
