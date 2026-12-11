import Foundation

/// Just enough ISO BMFF to put a restarted fragmented MP4 transcode back together: read a `moov`'s tracks,
/// and shift a `moof` onto the end of a file (decode times, sequence number, absolute data offsets).
enum FMP4 {
    struct Malformed: Error {}

    /// A track as the stitcher needs it, and where its samples end so far.
    struct Track: Codable, Sendable, Hashable {
        let id: UInt32
        let timescale: UInt32
        let isVideo: Bool
        /// The sample duration for fragments that name none, from the track's `trex`.
        var defaultDuration: UInt32 = 0
        /// The decode time just past the last sample, in `timescale` units.
        var end: UInt64 = 0
        /// The last sample's duration; for video, one frame.
        var lastDuration: UInt32 = 0
    }

    /// One box inside a parent's bytes.
    struct Box {
        let type: String
        let start: Int
        let body: Int
        let end: Int
    }

    /// A box header at the start of `data`, once enough of it has arrived.
    static func header(_ data: Data) -> (type: String, headerSize: Int, size: Int)? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data.prefix(16))
        let type = String(decoding: bytes[4..<8], as: UTF8.self)
        guard bytes.u32(0) == 1 else { return (type, 8, Int(bytes.u32(0))) }
        guard bytes.count >= 16 else { return nil }
        return (type, 16, Int(clamping: bytes.u64(8)))
    }

    /// The boxes directly inside `range` of `bytes`.
    static func children(_ bytes: [UInt8], _ range: Range<Int>) throws -> [Box] {
        var boxes: [Box] = []
        var at = range.lowerBound
        while at + 8 <= range.upperBound {
            var size = Int(bytes.u32(at))
            var header = 8
            if size == 1 {
                guard at + 16 <= range.upperBound else { throw Malformed() }
                size = Int(clamping: bytes.u64(at + 8))
                header = 16
            }
            guard size >= header, at + size <= range.upperBound else { throw Malformed() }
            boxes.append(Box(type: String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), start: at, body: at + header, end: at + size))
            at += size
        }
        return boxes
    }

    static func body(_ bytes: [UInt8]) throws -> Range<Int> {
        guard let header = header(Data(bytes.prefix(16))), header.size == bytes.count else { throw Malformed() }
        return header.headerSize..<bytes.count
    }

    static func tracks(moov: [UInt8]) throws -> [Track] {
        var tracks: [Track] = []
        var defaults: [UInt32: UInt32] = [:]
        for box in try children(moov, body(moov)) {
            if box.type == "trak" { tracks.append(try track(moov, box)) }
            if box.type == "mvex" {
                for trex in try children(moov, box.body..<box.end) where trex.type == "trex" {
                    defaults[try moov.u32(trex.body + 4, in: trex)] = try moov.u32(trex.body + 12, in: trex)
                }
            }
        }
        return tracks.map { track in
            var track = track
            track.defaultDuration = defaults[track.id] ?? 0
            return track
        }
    }

    private static func track(_ bytes: [UInt8], _ trak: Box) throws -> Track {
        var id: UInt32?
        var timescale: UInt32?
        var isVideo = false
        for box in try children(bytes, trak.body..<trak.end) {
            if box.type == "tkhd" { id = try bytes.u32(box.body + (try bytes.u32(box.body, in: box) >> 24 == 1 ? 20 : 12), in: box) }
            guard box.type == "mdia" else { continue }
            for inner in try children(bytes, box.body..<box.end) {
                if inner.type == "mdhd" { timescale = try bytes.u32(inner.body + (try bytes.u32(inner.body, in: inner) >> 24 == 1 ? 20 : 12), in: inner) }
                if inner.type == "hdlr" { isVideo = try bytes.u32(inner.body + 8, in: inner) == 0x7669_6465 } // "vide"
            }
        }
        guard let id, let timescale, timescale > 0 else { throw Malformed() }
        return Track(id: id, timescale: timescale, isVideo: isVideo)
    }

    /// What a shifted fragment holds, per track: its first decode time, its samples' total duration and the last one's.
    struct Fragment {
        var sequence: UInt32 = 0
        var tracks: [UInt32: (start: UInt64, duration: UInt64, last: UInt32)] = [:]
    }

    /// Shifts a whole `moof` in place: each track's decode time by `offsets`, the sequence number by
    /// `sequenceOffset`, and absolute data offsets by `moved`, the bytes the fragment moved between stream and file.
    static func shift(moof bytes: inout [UInt8], offsets: [UInt32: UInt64], sequenceOffset: UInt32, moved: Int64,
                      tracks: [Track]) throws -> Fragment {
        var fragment = Fragment()
        for box in try children(bytes, body(bytes)) {
            if box.type == "mfhd" {
                fragment.sequence = try bytes.u32(box.body + 4, in: box) &+ sequenceOffset
                bytes.put32(fragment.sequence, at: box.body + 4)
            }
            guard box.type == "traf" else { continue }
            var id: UInt32 = 0
            var defaultDuration: UInt32?
            var start: UInt64 = 0
            var duration: UInt64 = 0
            var last: UInt32 = 0
            for inner in try children(bytes, box.body..<box.end) {
                switch inner.type {
                case "tfhd":
                    let flags = try bytes.u32(inner.body, in: inner) & 0xFF_FFFF
                    id = try bytes.u32(inner.body + 4, in: inner)
                    var at = inner.body + 8
                    if flags & 0x1 != 0 {
                        let base = Int64(bitPattern: try bytes.u64(at, in: inner)) + moved
                        bytes.put64(UInt64(bitPattern: base), at: at)
                        at += 8
                    }
                    if flags & 0x2 != 0 { at += 4 }
                    if flags & 0x8 != 0 { defaultDuration = try bytes.u32(at, in: inner) }
                case "tfdt":
                    let offset = offsets[id] ?? 0
                    if try bytes.u32(inner.body, in: inner) >> 24 == 1 {
                        start = try bytes.u64(inner.body + 4, in: inner) + offset
                        bytes.put64(start, at: inner.body + 4)
                    } else {
                        start = UInt64(try bytes.u32(inner.body + 4, in: inner)) + offset
                        guard start <= UInt32.max else { throw Malformed() }
                        bytes.put32(UInt32(start), at: inner.body + 4)
                    }
                case "trun":
                    let flags = try bytes.u32(inner.body, in: inner) & 0xFF_FFFF
                    let count = Int(try bytes.u32(inner.body + 4, in: inner))
                    let first = inner.body + 8 + (flags & 0x1 != 0 ? 4 : 0) + (flags & 0x4 != 0 ? 4 : 0)
                    let stride = [0x100, 0x200, 0x400, 0x800].count { flags & $0 != 0 } * 4
                    if flags & 0x100 != 0 {
                        for sample in 0..<count {
                            last = try bytes.u32(first + sample * stride, in: inner)
                            duration += UInt64(last)
                        }
                    } else if count > 0 {
                        last = defaultDuration ?? tracks.first { $0.id == id }?.defaultDuration ?? 0
                        duration += UInt64(count) * UInt64(last)
                    }
                default:
                    break
                }
            }
            fragment.tracks[id] = (start, duration, last)
        }
        return fragment
    }

    /// Where the next part of a transcode starts: past every track's end so no decode time repeats, and on the
    /// video's frame grid so the restart's first frame, which ffmpeg seeks to exactly, lands at its own time.
    static func resumeTime(_ tracks: [Track]) -> TimeInterval {
        let latest = tracks.map { Double($0.end) / Double($0.timescale) }.max() ?? 0
        guard let video = tracks.first(where: \.isVideo), video.lastDuration > 0 else { return latest }
        let frames = ((latest * Double(video.timescale) - Double(video.end)) / Double(video.lastDuration)).rounded(.up)
        return (Double(video.end) + max(0, frames) * Double(video.lastDuration)) / Double(video.timescale)
    }
}

extension [UInt8] {
    func u32(_ at: Int) -> UInt32 {
        self[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func u64(_ at: Int) -> UInt64 {
        self[at..<(at + 8)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// A field that must lie inside `box`, which a malformed box may not hold.
    func u32(_ at: Int, in box: FMP4.Box) throws -> UInt32 {
        guard at + 4 <= box.end else { throw FMP4.Malformed() }
        return u32(at)
    }

    func u64(_ at: Int, in box: FMP4.Box) throws -> UInt64 {
        guard at + 8 <= box.end else { throw FMP4.Malformed() }
        return u64(at)
    }

    mutating func put32(_ value: UInt32, at: Int) {
        for i in 0..<4 { self[at + i] = UInt8(truncatingIfNeeded: value >> (24 - 8 * i)) }
    }

    mutating func put64(_ value: UInt64, at: Int) {
        for i in 0..<8 { self[at + i] = UInt8(truncatingIfNeeded: value >> (56 - 8 * i)) }
    }
}
