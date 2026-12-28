import Foundation

/// Just enough ISO BMFF to put HLS fMP4 segments end to end in one file: read a segment's samples, renumber it,
/// and drop the tail that a restarted transcode repeats at the head of the next segment.
enum FMP4 {
    struct Malformed: Error {}

    /// One box inside a parent's bytes.
    struct Box {
        let type: String
        let start: Int
        let body: Int
        let end: Int
    }

    /// Where a track's first sample sits, in its timescale.
    struct Start: Hashable {
        let decode: Int64
        let presentation: Int64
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
            guard size >= header, size <= range.upperBound - at else { throw Malformed() }
            boxes.append(Box(type: String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), start: at, body: at + header, end: at + size))
            at += size
        }
        return boxes
    }

    /// Each track's sample duration for fragments that name none, from an init segment's `trex` boxes.
    static func defaultDurations(initSegment bytes: [UInt8]) throws -> [UInt32: UInt32] {
        var durations: [UInt32: UInt32] = [:]
        for moov in try children(bytes, 0..<bytes.count) where moov.type == "moov" {
            for mvex in try children(bytes, moov.body..<moov.end) where mvex.type == "mvex" {
                for trex in try children(bytes, mvex.body..<mvex.end) where trex.type == "trex" {
                    durations[try bytes.u32(trex.body + 4, in: trex)] = try bytes.u32(trex.body + 12, in: trex)
                }
            }
        }
        return durations
    }

    /// One media segment as ffmpeg's HLS muxer writes it: a `moof` whose data offsets count from itself, with one
    /// `trun` per track, and its `mdat`.
    struct Segment {
        struct Sample {
            let decode: Int64
            let duration: Int64
            let presentation: Int64
            let size: Int
        }

        struct Run {
            let track: UInt32
            let trun: Box
            /// Where the first sample entry starts, and each entry's size.
            let entries: Int
            let entrySize: Int
            /// Where the run's data starts, counted from the `moof`.
            let dataOffset: Int
            let samples: [Sample]
        }

        let bytes: [UInt8]
        let moof: Box
        let mdat: Box
        let runs: [Run]

        init(_ bytes: [UInt8], defaultDurations: [UInt32: UInt32]) throws {
            let top = try children(bytes, 0..<bytes.count)
            guard let moof = top.first(where: { $0.type == "moof" }),
                  let mdat = top.first(where: { $0.type == "mdat" && $0.start > moof.start }) else { throw Malformed() }
            self.bytes = bytes
            self.moof = moof
            self.mdat = mdat
            runs = try children(bytes, moof.body..<moof.end).filter { $0.type == "traf" }.map {
                try Self.run(bytes, traf: $0, defaultDurations: defaultDurations)
            }
        }

        private static func run(_ bytes: [UInt8], traf: Box, defaultDurations: [UInt32: UInt32]) throws -> Run {
            let boxes = try children(bytes, traf.body..<traf.end)
            let truns = boxes.filter { $0.type == "trun" }
            guard let tfhd = boxes.first(where: { $0.type == "tfhd" }), let tfdt = boxes.first(where: { $0.type == "tfdt" }),
                  truns.count == 1, let trun = truns.first, trun.body - trun.start == 8 else { throw Malformed() }

            let flags = try bytes.u32(tfhd.body, in: tfhd) & 0xFF_FFFF
            // Absolute offsets would point into the segment rather than the file; ffmpeg counts from the moof.
            guard flags & 0x1 == 0, flags & 0x2_0000 != 0 else { throw Malformed() }
            let track = try bytes.u32(tfhd.body + 4, in: tfhd)
            var at = tfhd.body + 8 + (flags & 0x2 != 0 ? 4 : 0)
            var defaultDuration = defaultDurations[track].map(Int64.init)
            var defaultSize: Int?
            if flags & 0x8 != 0 {
                defaultDuration = Int64(try bytes.u32(at, in: tfhd))
                at += 4
            }
            if flags & 0x10 != 0 { defaultSize = Int(try bytes.u32(at, in: tfhd)) }

            // ffmpeg starts AAC a priming frame early, below zero, which only reads right as a signed time.
            var decode = try bytes.u32(tfdt.body, in: tfdt) >> 24 == 1
                ? Int64(bitPattern: try bytes.u64(tfdt.body + 4, in: tfdt)) : Int64(try bytes.u32(tfdt.body + 4, in: tfdt))

            let header = try bytes.u32(trun.body, in: trun)
            let runFlags = header & 0xFF_FFFF
            guard runFlags & 0x1 != 0 else { throw Malformed() }
            let count = Int(try bytes.u32(trun.body + 4, in: trun))
            let dataOffset = Int(Int32(bitPattern: try bytes.u32(trun.body + 8, in: trun)))
            let entries = trun.body + 12 + (runFlags & 0x4 != 0 ? 4 : 0)
            let entrySize = [0x100, 0x200, 0x400, 0x800].count { runFlags & $0 != 0 } * 4
            guard count < 1_000_000, entries + count * entrySize <= trun.end else { throw Malformed() }

            var samples: [Sample] = []
            samples.reserveCapacity(count)
            for i in 0..<count {
                var field = entries + i * entrySize
                func next() -> UInt32 {
                    defer { field += 4 }
                    return bytes.u32(field)
                }
                let duration = runFlags & 0x100 != 0 ? Int64(next()) : defaultDuration
                let size = runFlags & 0x200 != 0 ? Int(next()) : defaultSize
                if runFlags & 0x400 != 0 { _ = next() }
                let offset = runFlags & 0x800 != 0 ? next() : 0
                guard let duration, let size else { throw Malformed() }
                let composition = header >> 24 == 1 ? Int64(Int32(bitPattern: offset)) : Int64(offset)
                samples.append(Sample(decode: decode, duration: duration, presentation: decode + composition, size: size))
                decode += duration
            }
            return Run(track: track, trun: trun, entries: entries, entrySize: entrySize, dataOffset: dataOffset, samples: samples)
        }

        /// Each track's first sample.
        var starts: [UInt32: Start] {
            var starts: [UInt32: Start] = [:]
            for run in runs {
                if let first = run.samples.first { starts[run.track] = Start(decode: first.decode, presentation: first.presentation) }
            }
            return starts
        }

        /// Whether the segment stops well short of where `next` starts, as one cut off by its transcode being stopped does.
        func endsShort(of next: [UInt32: Start]) -> Bool {
            runs.contains { run in
                guard let first = run.samples.first, let last = run.samples.last, let start = next[run.track] else { return false }
                let span = start.decode - first.decode
                return span > 0 && Double(last.decode + last.duration - first.decode) < Double(span) * 0.95
            }
        }

        /// How many of a run's samples come before `next`: all up to the first, in decode order, that the next
        /// segment repeats, by showing at or after its start or decoding past it, as a restarted transcode's does.
        static func kept(_ samples: [Sample], before next: Start?) -> Int {
            guard let next else { return samples.count }
            return samples.firstIndex { $0.presentation >= next.presentation || $0.decode + $0.duration > next.decode } ?? samples.count
        }

        /// The segment as it goes in the file, in pieces to write in order: its `moof` numbered `sequence` and short
        /// of the samples that run into the segment starting at `next`, then its `mdat`. A `styp` or the like is left out.
        func assembled(sequence: UInt32, before next: [UInt32: Start]) throws -> [ArraySlice<UInt8>] {
            let kept = runs.map { Self.kept($0.samples, before: next[$0.track]) }
            let payload = mdat.body..<mdat.end
            // The dropped samples' data, as ranges of the payload.
            let dropped = zip(runs, kept).compactMap { run, kept -> Range<Int>? in
                guard kept < run.samples.count else { return nil }
                let start = moof.start + run.dataOffset - payload.lowerBound
                let size = { (samples: ArraySlice<Sample>) in samples.reduce(0) { $0 + $1.size } }
                return (start + size(run.samples.prefix(kept)))..<(start + size(run.samples[...]))
            }.sorted { $0.lowerBound < $1.lowerBound }
            guard dropped.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= payload.count }) else { throw Malformed() }

            var head: [UInt8] = []
            var offsetFields: [(at: Int, run: Run)] = []
            try rebuild(moof, into: &head) { box, out in
                switch box.type {
                case "mfhd":
                    out += bytes[box.start..<box.end]
                    out.put32(sequence, at: out.count - (box.end - box.body) + 4)
                    return true
                case "trun":
                    guard let i = runs.firstIndex(where: { $0.trun.start == box.start }) else { return false }
                    let run = runs[i]
                    let at = out.count
                    out += bytes[box.start..<(run.entries + kept[i] * run.entrySize)]
                    out.put32(UInt32(out.count - at), at: at)
                    out.put32(UInt32(kept[i]), at: at + 12)
                    offsetFields.append((at + 16, run))
                    return true
                default:
                    return false
                }
            }

            let moofSize = head.count
            let headerSize = mdat.body - mdat.start
            for (at, run) in offsetFields {
                let position = moof.start + run.dataOffset - payload.lowerBound
                let shift = dropped.filter { $0.upperBound <= position }.reduce(0) { $0 + $1.count }
                head.put32(UInt32(bitPattern: Int32(moofSize + headerSize + position - shift)), at: at)
            }
            var pieces: [ArraySlice<UInt8>] = []
            var from = payload.lowerBound
            for range in dropped {
                pieces.append(bytes[from..<(payload.lowerBound + range.lowerBound)])
                from = payload.lowerBound + range.upperBound
            }
            pieces.append(bytes[from..<payload.upperBound])
            let dataSize = pieces.reduce(0) { $0 + $1.count }
            if headerSize == 16 {
                head += [0, 0, 0, 1] + Array("mdat".utf8) + [UInt8](repeating: 0, count: 8)
                head.put64(UInt64(16 + dataSize), at: moofSize + 8)
            } else {
                head += [0, 0, 0, 0] + Array("mdat".utf8)
                head.put32(UInt32(8 + dataSize), at: moofSize)
            }
            return [head[...]] + pieces
        }

        /// Writes `box` and, recursively through `traf`s, its children, letting `replace` write any of them its own way.
        private func rebuild(_ box: Box, into out: inout [UInt8], replace: (Box, inout [UInt8]) throws -> Bool) throws {
            guard box.body - box.start == 8 else { throw Malformed() }
            let at = out.count
            out += bytes[box.start..<box.body]
            for child in try children(bytes, box.body..<box.end) where try !replace(child, &out) {
                if child.type == "traf" { try rebuild(child, into: &out, replace: replace) } else { out += bytes[child.start..<child.end] }
            }
            out.put32(UInt32(out.count - at), at: at)
        }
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
