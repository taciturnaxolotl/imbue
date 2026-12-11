import Foundation
import Testing
@testable import DownloadKit

/// fMP4 HLS segments the way Jellyfin's ffmpeg writes them: video track 1 (frames of 1001, sizes, flags and
/// composition offsets per sample), audio track 2 (frames of 1024, sizes per sample), data offsets counted from the
/// moof, each sample's bytes filled with its own value.
enum Fixture {
    static func u32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    static func u64(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) } }
    static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] { u32(UInt32(8 + payload.count)) + Array(type.utf8) + payload }
    static func full(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ payload: [UInt8]) -> [UInt8] {
        box(type, [version] + u32(flags).dropFirst() + payload)
    }

    static let initSegment = box("ftyp", Array("iso6".utf8) + u32(512))
        + box("moov", box("mvex", full("trex", u32(1) + u32(1) + u32(1001) + u32(0) + u32(0))
            + full("trex", u32(2) + u32(1) + u32(1024) + u32(0) + u32(0))))

    static func videoFill(_ i: Int) -> UInt8 { UInt8(0x10 + i) }
    static func audioFill(_ i: Int) -> UInt8 { UInt8(0x80 + i) }

    /// A segment of video frames from `videoStart` with `offsets` as their composition offsets, and `audioFrames`
    /// audio frames from `audioStart`.
    static func segment(sequence: UInt32, videoStart: UInt64, offsets: [UInt32], audioStart: UInt64, audioFrames: Int) -> [UInt8] {
        let videoSizes = offsets.indices.map { 10 + $0 }
        let audioSizes = (0..<audioFrames).map { 4 + $0 % 3 }
        func moof(_ videoOffset: Int, _ audioOffset: Int) -> [UInt8] {
            let video = box("traf", full("tfhd", flags: 0x20038, u32(1) + u32(1001) + u32(0) + u32(0x0101_0000))
                + full("tfdt", version: 1, u64(videoStart))
                + full("trun", flags: 0xE01, u32(UInt32(offsets.count)) + u32(UInt32(videoOffset))
                    + zip(videoSizes, offsets).flatMap { u32(UInt32($0)) + u32(0) + u32($1) }))
            let audio = box("traf", full("tfhd", flags: 0x20038, u32(2) + u32(1024) + u32(0) + u32(0x0200_0000))
                + full("tfdt", version: 1, u64(audioStart))
                + full("trun", flags: 0x201, u32(UInt32(audioFrames)) + u32(UInt32(audioOffset)) + audioSizes.flatMap { u32(UInt32($0)) }))
            return box("moof", full("mfhd", u32(sequence)) + video + audio)
        }
        let size = moof(0, 0).count
        let videoData = videoSizes.enumerated().flatMap { [UInt8](repeating: videoFill($0), count: $1) }
        let audioData = audioSizes.enumerated().flatMap { [UInt8](repeating: audioFill($0), count: $1) }
        return box("styp", Array("msdh".utf8) + u32(0)) + moof(size + 8, size + 8 + videoData.count) + box("mdat", videoData + audioData)
    }

    /// Segment `n` of a transcode running straight through: ten frames each shown a frame after decoding, and audio to match.
    static func continuous(_ n: Int) -> [UInt8] {
        segment(sequence: UInt32(n), videoStart: UInt64(n) * 10_010, offsets: Array(repeating: 1001, count: 10),
                audioStart: UInt64(n) * 20_480, audioFrames: 20)
    }
}

/// What a written file holds: its top-level boxes, its moofs' sequence numbers, and each sample's first byte read
/// through its run's data offset, which proves the offsets.
struct Parsed {
    var types: [String] = []
    var sequences: [UInt32] = []
    var fills: [[UInt8]] = []
    var samples: [[FMP4.Segment.Sample]] = []

    init(_ bytes: [UInt8]) throws {
        let top = try FMP4.children(bytes, 0..<bytes.count)
        types = top.map(\.type)
        let defaults = try FMP4.defaultDurations(initSegment: Fixture.initSegment)
        for (moof, mdat) in zip(top.filter { $0.type == "moof" }, top.filter { $0.type == "mdat" }) {
            let segment = try FMP4.Segment(Array(bytes[moof.start..<mdat.end]), defaultDurations: defaults)
            for box in try FMP4.children(segment.bytes, segment.moof.body..<segment.moof.end) where box.type == "mfhd" {
                sequences.append(segment.bytes.u32(box.body + 4))
            }
            for run in segment.runs {
                var at = run.dataOffset
                fills.append(run.samples.map { sample in
                    defer { at += sample.size }
                    return segment.bytes[at]
                })
                samples.append(run.samples)
                #expect(at <= segment.bytes.count)
            }
        }
    }
}

@Suite struct FragmentedMP4Tests {
    let defaults = try! FMP4.defaultDurations(initSegment: Fixture.initSegment)

    @Test func readsDefaultDurationsFromTheInitSegment() {
        #expect(defaults == [1: 1001, 2: 1024])
    }

    @Test func readsSamplesAndStarts() throws {
        let segment = try FMP4.Segment(Fixture.continuous(2), defaultDurations: defaults)
        #expect(segment.runs.map(\.track) == [1, 2])
        #expect(segment.runs[0].samples.count == 10)
        #expect(segment.runs[0].samples[3].decode == 20_020 + 3003)
        #expect(segment.runs[0].samples[3].presentation == 20_020 + 4004)
        #expect(segment.runs[1].samples.allSatisfy { $0.duration == 1024 })
        #expect(segment.starts == [1: .init(decode: 20_020, presentation: 21_021), 2: .init(decode: 40_960, presentation: 40_960)])
    }

    @Test func keepsAContinuousSegmentWholeRenumberedWithoutItsStyp() throws {
        let segment = try FMP4.Segment(Fixture.continuous(1), defaultDurations: defaults)
        let next = try FMP4.Segment(Fixture.continuous(2), defaultDurations: defaults)
        let bytes = try segment.assembled(sequence: 7, before: next.starts).flatMap { $0 }
        let parsed = try Parsed(bytes)
        #expect(parsed.types == ["moof", "mdat"])
        #expect(parsed.sequences == [7])
        #expect(parsed.fills == [(0..<10).map(Fixture.videoFill), (0..<20).map(Fixture.audioFill)])
        #expect(bytes.count == Fixture.continuous(1).count - 16)
    }

    /// As measured on the demo server: the old transcode's last P frame shows at the restart's first frame, its last
    /// B frame decodes at it, and its last audio frame runs 10 ms into the restart's first.
    @Test func dropsTheTailARestartRepeats() throws {
        let offsets = Array(repeating: UInt32(1001), count: 8) + [2002, 0]
        let segment = try FMP4.Segment(Fixture.segment(sequence: 1, videoStart: 0, offsets: offsets, audioStart: 0, audioFrames: 20),
                                       defaultDurations: defaults)
        let restart: [UInt32: FMP4.Start] = [1: .init(decode: 9009, presentation: 10_010), 2: .init(decode: 20_000, presentation: 20_000)]
        #expect(FMP4.Segment.kept(segment.runs[0].samples, before: restart[1]) == 8)
        #expect(FMP4.Segment.kept(segment.runs[1].samples, before: restart[2]) == 19)

        let parsed = try Parsed(segment.assembled(sequence: 3, before: restart).flatMap { $0 })
        #expect(parsed.fills == [(0..<8).map(Fixture.videoFill), (0..<19).map(Fixture.audioFill)])
        #expect(parsed.samples[0].last.map { $0.decode + $0.duration } == 8008)
        #expect(parsed.samples[1].last.map { $0.decode + $0.duration } == 19_456)
    }

    @Test func tellsASegmentCutShortFromOneThatRunsOn() throws {
        let segment = try FMP4.Segment(Fixture.continuous(1), defaultDurations: defaults)
        #expect(!segment.endsShort(of: try FMP4.Segment(Fixture.continuous(2), defaultDurations: defaults).starts))
        #expect(segment.endsShort(of: try FMP4.Segment(Fixture.continuous(3), defaultDurations: defaults).starts))
        #expect(!segment.endsShort(of: [:]))
    }

    @Test func refusesSegmentsWithAbsoluteOffsets() throws {
        var bytes = Fixture.continuous(0)
        let tfhd = try #require((0..<(bytes.count - 4)).first { bytes[$0..<($0 + 4)].elementsEqual("tfhd".utf8) })
        bytes.put32(0x1, at: tfhd + 4)
        #expect(throws: FMP4.Malformed.self) { try FMP4.Segment(bytes, defaultDurations: defaults) }
    }

    @Test func rejectsGarbage() {
        #expect(throws: FMP4.Malformed.self) { try FMP4.Segment(Fixture.u32(4) + Array("moof".utf8), defaultDurations: defaults) }
        #expect(throws: FMP4.Malformed.self) { try FMP4.Segment(Fixture.initSegment, defaultDurations: defaults) }
    }
}
