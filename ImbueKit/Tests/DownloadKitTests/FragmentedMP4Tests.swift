import Foundation
import Testing
@testable import DownloadKit

/// A tiny fragmented MP4 the way Jellyfin's ffmpeg writes one: video track 1 at 24000 (frames of 1001),
/// audio track 2 at 48000 (frames of 1024), `tfhd` with absolute base data offsets, then an `mfra` at the end.
enum Fixture {
    static func u32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    static func u64(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) } }
    static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] { u32(UInt32(8 + payload.count)) + Array(type.utf8) + payload }
    static func full(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ payload: [UInt8]) -> [UInt8] {
        box(type, [version] + u32(flags).dropFirst() + payload)
    }

    static func moov(audioTimescale: UInt32 = 48000) -> [UInt8] {
        func trak(_ id: UInt32, _ timescale: UInt32, _ handler: String) -> [UInt8] {
            box("trak", full("tkhd", u32(0) + u32(0) + u32(id) + [UInt8](repeating: 0, count: 68))
                + box("mdia", full("mdhd", u32(0) + u32(0) + u32(timescale) + u32(0) + u32(0))
                    + full("hdlr", u32(0) + Array(handler.utf8) + [UInt8](repeating: 0, count: 13))))
        }
        func trex(_ id: UInt32, _ duration: UInt32) -> [UInt8] { full("trex", u32(id) + u32(1) + u32(duration) + u32(0) + u32(0)) }
        return box("moov", trak(1, 24000, "vide") + trak(2, audioTimescale, "soun") + box("mvex", trex(1, 1001) + trex(2, 1024)))
    }

    /// A fragment of `frames` video frames and twice as many audio frames, both from decode time 0 plus `start`.
    static func fragment(sequence: UInt32, videoStart: UInt64, audioStart: UInt32, frames: UInt32, at offset: Int, fill: UInt8) -> [UInt8] {
        func traf(_ id: UInt32, tfdt: [UInt8], count: UInt32, base: UInt64) -> [UInt8] {
            box("traf", full("tfhd", flags: 0x1, u32(id) + u64(base))
                + tfdt
                + full("trun", flags: 0x201, u32(count) + u32(0) + [UInt8]((0..<count).flatMap { _ in u32(4) })))
        }
        func moof(base: UInt64) -> [UInt8] {
            box("moof", full("mfhd", u32(sequence))
                + traf(1, tfdt: full("tfdt", version: 1, u64(videoStart)), count: frames, base: base)
                + traf(2, tfdt: full("tfdt", u32(audioStart)), count: frames * 2, base: base))
        }
        // ffmpeg's base data offset is the moof's own position in the stream.
        let header = moof(base: UInt64(offset))
        return header + box("mdat", [UInt8](repeating: fill, count: Int(frames) * 12))
    }

    static let ftyp = box("ftyp", Array("isom".utf8) + u32(512))
    static let mfra = box("mfra", full("mfro", u32(16)))

    /// A whole stream: header, then `count` fragments of 10 frames, then an `mfra`.
    static func stream(count: Int, fill: UInt8, audioTimescale: UInt32 = 48000) -> [UInt8] {
        var bytes = ftyp + moov(audioTimescale: audioTimescale)
        for i in 0..<count {
            bytes += fragment(sequence: UInt32(i + 1), videoStart: UInt64(i) * 10_010, audioStart: UInt32(i) * 20_480,
                              frames: 10, at: bytes.count, fill: fill &+ UInt8(i))
        }
        return bytes + mfra
    }
}

/// What a stitched file holds, fragment by fragment.
struct Parsed {
    var types: [String] = []
    var sequences: [UInt32] = []
    var videoTimes: [UInt64] = []
    var audioTimes: [UInt64] = []
    /// Each moof's absolute base data offset against where it actually sits.
    var baseOffsets: [(base: UInt64, at: Int)] = []
    var payloads: [UInt8] = []

    init(_ bytes: [UInt8]) throws {
        for top in try FMP4.children(bytes, 0..<bytes.count) {
            types.append(top.type)
            if top.type == "mdat" { payloads.append(bytes[top.body]) }
            guard top.type == "moof" else { continue }
            for box in try FMP4.children(bytes, top.body..<top.end) {
                if box.type == "mfhd" { sequences.append(bytes.u32(box.body + 4)) }
                guard box.type == "traf" else { continue }
                var id: UInt32 = 0
                for inner in try FMP4.children(bytes, box.body..<box.end) {
                    if inner.type == "tfhd" {
                        id = bytes.u32(inner.body + 4)
                        baseOffsets.append((bytes.u64(inner.body + 8), top.start))
                    }
                    if inner.type == "tfdt" {
                        let time = bytes[inner.body] == 1 ? bytes.u64(inner.body + 4) : UInt64(bytes.u32(inner.body + 4))
                        if id == 1 { videoTimes.append(time) } else { audioTimes.append(time) }
                    }
                }
            }
        }
    }
}

@Suite struct FragmentedMP4Tests {
    let file = URL.temporaryDirectory.appending(path: "fmp4-\(UUID().uuidString).mp4")

    /// Feeds `bytes` in awkward chunks, as a network would.
    func feed(_ writer: FragmentWriter, _ bytes: [UInt8], chunk: Int = 7) throws {
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            try writer.append(Data(bytes[start..<min(start + chunk, bytes.count)]))
        }
    }

    @Test func readsTracksFromTheMoov() throws {
        let tracks = try FMP4.tracks(moov: Fixture.moov())
        #expect(tracks.map(\.id) == [1, 2])
        #expect(tracks.map(\.timescale) == [24000, 48000])
        #expect(tracks.map(\.isVideo) == [true, false])
        #expect(tracks.map(\.defaultDuration) == [1001, 1024])
    }

    @Test func resumeTimeClearsEveryTrackOnTheFrameGrid() {
        // Measured on prattle: the first fragment's video ends at 250250/24000, its audio at 501760/48000.
        let tracks = [
            FMP4.Track(id: 1, timescale: 24000, isVideo: true, end: 250_250, lastDuration: 1001),
            FMP4.Track(id: 2, timescale: 48000, isVideo: false, end: 501_760, lastDuration: 1024),
        ]
        #expect(FMP4.resumeTime(tracks) == 251_251.0 / 24000)
        #expect(FMP4.resumeTime([tracks[0]]) == 250_250.0 / 24000)
    }

    @Test func shiftsTimesSequenceAndDataOffsets() throws {
        let fragment = Fixture.fragment(sequence: 1, videoStart: 0, audioStart: 0, frames: 10, at: 1000, fill: 0)
        var moof = Array(fragment.prefix(Int(fragment.u32(0))))
        let shifted = try FMP4.shift(moof: &moof, offsets: [1: 11011, 2: 22022], sequenceOffset: 4, moved: 500,
                                     tracks: try FMP4.tracks(moov: Fixture.moov()))
        #expect(shifted.sequence == 5)
        #expect(shifted.tracks[1]?.start == 11011)
        #expect(shifted.tracks[1]?.duration == 10_010)
        #expect(shifted.tracks[2]?.duration == 20_480)
        let parsed = try Parsed(moof)
        #expect(parsed.sequences == [5])
        #expect(parsed.videoTimes == [11011])
        #expect(parsed.audioTimes == [22022])
        #expect(parsed.baseOffsets.allSatisfy { $0.base == 1500 })
    }

    @Test func stitchesARestartOntoTheLastWholeFragment() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        // The first part dies in the middle of its third fragment.
        let first = Fixture.stream(count: 3, fill: 0xA0)
        let cut = first.count - 60
        let writer = try FragmentWriter(file: file, from: TranscodeCheckpoint())
        try feed(writer, Array(first.prefix(cut)))
        #expect(!writer.isAtBoxBoundary)
        writer.close()
        let checkpoint = writer.checkpoint
        #expect(checkpoint.nextSequence == 3)
        #expect(checkpoint.tracks.map(\.end) == [20_020, 40_960])
        // Audio ends at 0.8533 s, so the restart begins on the next frame after it: 21 frames in.
        #expect(checkpoint.resumeTime == 21_021.0 / 24000)
        #expect(try Data(contentsOf: file).count == Int(checkpoint.length))

        // The restart numbers everything from zero again, and ends with an mfra.
        let resumed = try FragmentWriter(file: file, from: checkpoint)
        try feed(resumed, Fixture.stream(count: 2, fill: 0xB0), chunk: 13)
        #expect(resumed.isAtBoxBoundary)
        resumed.close()

        let parsed = try Parsed([UInt8](try Data(contentsOf: file)))
        #expect(parsed.types == ["ftyp", "moov", "moof", "mdat", "moof", "mdat", "moof", "mdat", "moof", "mdat"])
        #expect(parsed.sequences == [1, 2, 3, 4])
        #expect(parsed.videoTimes == [0, 10_010, 21_021, 31_031])
        #expect(parsed.audioTimes == [0, 20_480, 42_042, 62_522])
        #expect(parsed.baseOffsets.allSatisfy { $0.base == UInt64($0.at) })
        #expect(parsed.payloads == [0xA0, 0xA1, 0xB0, 0xB1])
        #expect(resumed.checkpoint.nextSequence == 5)
    }

    @Test func refusesARestartWithOtherTracks() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try FragmentWriter(file: file, from: TranscodeCheckpoint())
        try feed(writer, Fixture.stream(count: 1, fill: 0))
        writer.close()
        let resumed = try FragmentWriter(file: file, from: writer.checkpoint)
        #expect(throws: FMP4.Malformed.self) { try feed(resumed, Fixture.stream(count: 1, fill: 0, audioTimescale: 44100)) }
        resumed.close()
    }

    @Test func nothingBeforeTheFirstWholeFragmentCounts() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try FragmentWriter(file: file, from: TranscodeCheckpoint())
        try feed(writer, Array(Fixture.stream(count: 1, fill: 0).prefix(400)))
        writer.close()
        #expect(writer.checkpoint.length == 0)
        #expect(try Data(contentsOf: file).isEmpty)
    }

    @Test func rejectsGarbage() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try FragmentWriter(file: file, from: TranscodeCheckpoint())
        #expect(throws: FMP4.Malformed.self) { try writer.append(Data(Fixture.u32(4) + Array("moov".utf8))) }
        writer.close()
    }
}
