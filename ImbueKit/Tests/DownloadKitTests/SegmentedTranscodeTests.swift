import Foundation
import Testing
@testable import DownloadKit

@Suite struct SegmentedTranscodeTests {
    /// Jellyfin 10.10's main.m3u8 for a 122 s item at `SegmentLength=60`, queries shortened.
    static let playlist = """
    #EXTM3U
    #EXT-X-PLAYLIST-TYPE:VOD
    #EXT-X-VERSION:7
    #EXT-X-TARGETDURATION:60
    #EXT-X-MEDIA-SEQUENCE:0
    #EXT-X-MAP:URI="hls1/main/-1.mp4?PlaySessionId=p&runtimeTicks=0&actualSegmentLengthTicks=0"
    #EXTINF:60.000000, nodesc
    hls1/main/0.mp4?PlaySessionId=p&runtimeTicks=0&actualSegmentLengthTicks=600000000
    #EXTINF:60.000000, nodesc
    hls1/main/1.mp4?PlaySessionId=p&runtimeTicks=600000000&actualSegmentLengthTicks=600000000
    #EXTINF:1.954567, nodesc
    hls1/main/2.mp4?PlaySessionId=p&runtimeTicks=1200000000&actualSegmentLengthTicks=19545670
    #EXT-X-ENDLIST

    """

    let folder = URL.temporaryDirectory.appending(path: "segments-\(UUID().uuidString)", directoryHint: .isDirectory)

    func part(_ i: Int) -> URL { folder.appending(path: SegmentedTranscode.file(i)) }

    @Test func readsThePlaylist() throws {
        let transcode = try SegmentedTranscode(playlist: Self.playlist)
        #expect(transcode.parts.map { $0.uri.prefix(17) } == ["hls1/main/-1.mp4?", "hls1/main/0.mp4?P", "hls1/main/1.mp4?P", "hls1/main/2.mp4?P"])
        #expect(transcode.parts.map(\.duration) == [0, 60, 60, 1.954567])
        #expect(transcode.next == 0)
        #expect(transcode.expectedBytes == nil)
    }

    @Test func refusesPlaylistsWithoutAnInitSegmentOrSegments() {
        #expect(throws: DownloadError.self) { try SegmentedTranscode(playlist: "#EXTM3U\n#EXTINF:6,\nseg0.ts\n") }
        #expect(throws: DownloadError.self) { try SegmentedTranscode(playlist: "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXT-X-ENDLIST\n") }
    }

    @Test func namesParts() {
        #expect(SegmentedTranscode.file(12) == "part-12.mp4")
        #expect(SegmentedTranscode.part(of: "part-12.mp4") == 12)
        #expect(SegmentedTranscode.part(of: "media.mp4") == nil)
    }

    @Test func expectsTheSegmentsSoFarAtTheirRateOverTheRuntime() throws {
        var transcode = try SegmentedTranscode(playlist: Self.playlist)
        transcode.landed(0, bytes: 1441)
        #expect(transcode.expectedBytes == nil)
        transcode.landed(1, bytes: 6_000_000)
        #expect(transcode.expectedBytes == 1441 + Int64(100_000 * 121.954567))
        transcode.landed(2, bytes: 3_000_000)
        #expect(transcode.expectedBytes == 1441 + Int64(9_000_000 / 120 * 121.954567))
        #expect(transcode.receivedBytes == 9_001_441)
        // Only the part expected next counts.
        transcode.landed(1, bytes: 1)
        #expect(transcode.receivedBytes == 9_001_441)
    }

    @Test func appendsEachSegmentOnceTheNextIsHere() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "media.mp4")
        var transcode = try SegmentedTranscode(playlist: Self.playlist)
        // Segment 2 comes from a restarted transcode that repeats segment 1's last frame and audio frame.
        let restart = Fixture.segment(sequence: 1, videoStart: 20_020 - 1001, offsets: Array(repeating: 1001, count: 10),
                                      audioStart: 40_960 - 512, audioFrames: 20)
        let parts = [Fixture.initSegment, Fixture.continuous(0), Fixture.continuous(1), restart]

        func land(_ i: Int) throws {
            try Data(parts[i]).write(to: part(i))
            transcode.landed(i, bytes: Int64(parts[i].count))
            try transcode.append(into: file, part: part)
        }
        try land(0)
        #expect(transcode.appended == 1)
        try land(1)
        #expect(transcode.appended == 1)
        try land(2)
        #expect(transcode.appended == 2)
        #expect(!FileManager.default.fileExists(atPath: part(1).path))
        #expect(FileManager.default.fileExists(atPath: part(2).path))
        try land(3)
        #expect(transcode.isComplete)
        #expect(transcode.next == nil)

        let bytes = [UInt8](try Data(contentsOf: file))
        #expect(transcode.length == bytes.count)
        let parsed = try Parsed(bytes)
        #expect(parsed.types == ["ftyp", "moov", "moof", "mdat", "moof", "mdat", "moof", "mdat"])
        #expect(parsed.sequences == [1, 2, 3])
        #expect(parsed.fills.map(\.count) == [10, 20, 9, 19, 10, 20])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["media.mp4"])
    }

    @Test func fetchesASegmentCutShortAgainOnce() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "media.mp4")
        var transcode = try SegmentedTranscode(playlist: Self.playlist)
        // Segment 0 holds half its frames: its transcode was stopped before it was done.
        let short = Fixture.segment(sequence: 1, videoStart: 0, offsets: Array(repeating: 1001, count: 5), audioStart: 0, audioFrames: 10)
        func land(_ i: Int, _ bytes: [UInt8]) throws {
            try Data(bytes).write(to: part(i))
            transcode.landed(i, bytes: Int64(bytes.count))
            try transcode.append(into: file, part: part)
        }
        try land(0, Fixture.initSegment)
        try land(1, short)
        try land(2, Fixture.continuous(1))
        #expect(transcode.next == 1)
        #expect(transcode.appended == 1)
        #expect(!FileManager.default.fileExists(atPath: part(2).path))

        try land(1, short)
        try land(2, Fixture.continuous(1))
        #expect(transcode.appended == 2)
        #expect(transcode.next == 3)
    }

    @Test func picksUpAfterACrash() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "media.mp4")
        var transcode = try SegmentedTranscode(playlist: Self.playlist)
        for (i, bytes) in [Fixture.initSegment, Fixture.continuous(0), Fixture.continuous(1)].enumerated() {
            try Data(bytes).write(to: part(i))
            transcode.landed(i, bytes: Int64(bytes.count))
        }
        try transcode.append(into: file, part: part)
        #expect(transcode.appended == 2)
        // A part appended again before the crash took its record, and part 2 lost.
        let saved = transcode
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([1, 2, 3]))
        try handle.close()
        try FileManager.default.removeItem(at: part(2))

        var resumed = saved
        resumed.forgetMissing { FileManager.default.fileExists(atPath: part($0).path) }
        #expect(resumed.next == 2)
        try resumed.append(into: file, part: part)
        #expect(try Data(contentsOf: file).count == Int(saved.length))
    }
}
