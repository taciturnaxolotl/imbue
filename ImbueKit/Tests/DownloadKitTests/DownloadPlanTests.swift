import Foundation
import ServerKit
import Testing
@testable import DownloadKit

/// A source decoded the way the index stores one.
func source(bitrate: Int?, size: Int64? = nil, channels: Int = 2, extraAudio: Bool = false) throws -> MediaSource {
    var streams = [#"{"index":0,"type":"Video"}"#, #"{"index":1,"type":"Audio","channels":\#(channels)}"#]
    if extraAudio { streams.append(#"{"index":2,"type":"Audio","channels":2}"#) }
    streams.append(#"{"index":3,"type":"Subtitle","codec":"subrip"}"#)
    let json = #"{"id":"ms","container":"mkv","defaultAudioStreamIndex":1,"mediaStreams":[\#(streams.joined(separator: ","))]"#
        + (bitrate.map { #","bitrate":\#($0)"# } ?? "") + (size.map { #","size":\#($0)"# } ?? "") + "}"
    return try JSONDecoder().decode(MediaSource.self, from: Data(json.utf8))
}

@Suite struct DownloadPlanTests {
    let hour: TimeInterval = 3600

    @Test func smallOriginalIsFetchedAsIs() throws {
        let plan = DownloadPlan(.medium, source: try source(bitrate: 3_000_000, size: 1_400_000_000), runtime: hour, canDownloadOriginal: true)
        #expect(plan.fetch == .original)
        #expect(plan.estimatedBytes == 1_400_000_000)
    }

    @Test func bigOriginalIsTranscodedUnderTheCeiling() throws {
        let plan = DownloadPlan(.medium, source: try source(bitrate: 8_000_000), runtime: hour, canDownloadOriginal: true)
        guard case .transcode(let transcode) = plan.fetch else { Issue.record("expected a transcode"); return }
        #expect(transcode.maxWidth == 1280)
        #expect(transcode.videoBitrate == 3_000_000)
        #expect(transcode.audioChannels == 2)
        #expect(plan.estimatedBytes == Int64(Double(3_128_000) * hour / 8))
    }

    @Test func slackLetsANearlyFittingOriginalThrough() throws {
        #expect(DownloadPlan(.travel, source: try source(bitrate: 1_400_000), runtime: hour, canDownloadOriginal: true).isOriginal)
        #expect(!DownloadPlan(.travel, source: try source(bitrate: 1_600_000), runtime: hour, canDownloadOriginal: true).isOriginal)
    }

    @Test func withoutDownloadRightsASmallSourceTranscodesAtItsOwnBitrate() throws {
        let plan = DownloadPlan(.high, source: try source(bitrate: 2_000_000), runtime: hour, canDownloadOriginal: false)
        guard case .transcode(let transcode) = plan.fetch else { Issue.record("expected a transcode"); return }
        #expect(transcode.videoBitrate == 2_000_000)
        #expect(!plan.fellBack)
    }

    @Test func originalFallsBackToHighWithoutDownloadRights() throws {
        let plan = DownloadPlan(.original, source: try source(bitrate: 20_000_000, channels: 6), runtime: hour, canDownloadOriginal: false)
        guard case .transcode(let transcode) = plan.fetch else { Issue.record("expected a transcode"); return }
        #expect(plan.fellBack)
        #expect(transcode.maxWidth == 1920)
        #expect(transcode.audioChannels == 6)
        #expect(transcode.audioBitrate == DownloadPlan.surroundBitrate)
    }

    @Test func originalWithoutSizeIsEstimatedFromBitrate() throws {
        let plan = DownloadPlan(.original, source: try source(bitrate: 8_000_000), runtime: hour, canDownloadOriginal: true)
        #expect(plan.isOriginal)
        #expect(plan.estimatedBytes == 3_600_000_000)
        #expect(DownloadPlan(.original, source: try source(bitrate: nil), runtime: hour, canDownloadOriginal: true).estimatedBytes == nil)
    }

    @Test func burningInASubtitleForcesATranscode() throws {
        let plan = DownloadPlan(.medium, source: try source(bitrate: 1_000_000), runtime: hour, canDownloadOriginal: true, burnInSubtitle: 3)
        guard case .transcode(let transcode) = plan.fetch else { Issue.record("expected a transcode"); return }
        #expect(transcode.burnInSubtitle == 3)
    }

    @Test func surroundOnlyAtHigh() throws {
        let surround = try source(bitrate: 20_000_000, channels: 6)
        for (quality, channels) in [(DownloadQuality.high, 6), (.medium, 2), (.travel, 2)] {
            guard case .transcode(let transcode) = DownloadPlan(quality, source: surround, runtime: hour, canDownloadOriginal: true).fetch else {
                Issue.record("expected a transcode"); continue
            }
            #expect(transcode.audioChannels == channels)
        }
    }

    @Test func chosenAudioTrackDecidesSurround() throws {
        let plan = DownloadPlan(.high, source: try source(bitrate: 20_000_000, channels: 6, extraAudio: true), runtime: hour,
                                canDownloadOriginal: true, audio: 2)
        guard case .transcode(let transcode) = plan.fetch else { Issue.record("expected a transcode"); return }
        #expect(transcode.audioStreamIndex == 2)
        #expect(transcode.audioChannels == 2)
    }

    @Test func transcodedFileRenumbersWhatItKeeps() throws {
        var original = try source(bitrate: 20_000_000, channels: 6, extraAudio: true)
        original.defaultSubtitleStreamIndex = 3
        let file = original.transcodedFile(audio: 2, codec: "aac", channels: 2, subtitles: [3])
        #expect(file.streams.map(\.index) == [0, 1, 2])
        #expect(file.streams.map(\.type) == [.video, .audio, .subtitle])
        #expect(file.audioStream?.channels == 2)
        #expect(file.audioStream?.codec == "aac")
        #expect(file.defaultSubtitleStreamIndex == 2)
        #expect(file.streams(.subtitle).first?.isExternal == true)
        #expect(file.container == "mp4")
    }
}

@Suite struct EvictionTests {
    func download(_ id: String, bytes: Int64, watched: Bool, day: Double) -> Download {
        var item = Item(id: id, name: id, type: .movie)
        item.userData = UserData(played: watched)
        var download = Download(item: item, quality: .medium, audio: nil, burnInSubtitle: nil, addedAt: Date(timeIntervalSince1970: day * 86_400))
        download.bytesOnDisk = bytes
        return download
    }

    @Test func deletesOldestWatchedFirstUntilItFits() {
        let downloads = [
            download("new-watched", bytes: 30, watched: true, day: 3),
            download("unwatched", bytes: 50, watched: false, day: 0),
            download("old-watched", bytes: 20, watched: true, day: 1),
        ]
        #expect(Download.evictions(from: downloads, needed: 0, limit: 100) == [])
        #expect(Download.evictions(from: downloads, needed: 20, limit: 100) == ["old-watched"])
        #expect(Download.evictions(from: downloads, needed: 40, limit: 100) == ["old-watched", "new-watched"])
    }

    @Test func refusesWhenUnwatchedAloneDontFit() {
        let downloads = [download("unwatched", bytes: 50, watched: false, day: 0), download("watched", bytes: 20, watched: true, day: 1)]
        #expect(Download.evictions(from: downloads, needed: 60, limit: 100) == nil)
    }
}
