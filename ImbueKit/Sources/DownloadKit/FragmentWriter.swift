import Foundation

/// How far a transcode download got: the bytes of its whole fragments, and where its tracks end there.
struct TranscodeCheckpoint: Codable, Sendable, Hashable {
    var length: UInt64 = 0
    var nextSequence: UInt32 = 1
    var tracks: [FMP4.Track] = []

    /// Where the next part starts, in seconds of the item.
    var resumeTime: TimeInterval { FMP4.resumeTime(tracks) }
}

/// Writes one part of a transcode to disk as it arrives. The first part goes down as it comes; a later one, a
/// fresh transcode from the checkpoint's resume time, loses its header and has each fragment shifted onto the end.
/// Only whole fragments move the checkpoint, so the file up to it always plays, and is what the next part extends.
final class FragmentWriter {
    /// Jellyfin's fragments are a few MB; anything this size that isn't media data is garbage.
    static let largestBox = 64 << 20

    private(set) var checkpoint: TranscodeCheckpoint
    private let file: FileHandle
    private let resuming: Bool
    private let offsets: [UInt32: UInt64]
    private let sequenceOffset: UInt32
    private var buffer = Data()
    private var mdatLeft = 0
    /// Bytes of this part's stream consumed, and bytes in the file.
    private var streamOffset: Int64 = 0
    private var length: UInt64
    /// The fragment whose media data is arriving.
    private var fragment: FMP4.Fragment?

    init(file url: URL, from checkpoint: TranscodeCheckpoint) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: checkpoint.length)
        self.checkpoint = checkpoint
        length = checkpoint.length
        resuming = checkpoint.length > 0
        let start = checkpoint.resumeTime
        offsets = Dictionary(uniqueKeysWithValues: checkpoint.tracks.map { ($0.id, UInt64((start * Double($0.timescale)).rounded())) })
        sequenceOffset = resuming ? checkpoint.nextSequence - 1 : 0
    }

    /// Whether the stream stopped between boxes rather than in the middle of one.
    var isAtBoxBoundary: Bool { buffer.isEmpty && mdatLeft == 0 }

    func append(_ data: Data) throws {
        buffer.append(data)
        while true {
            if mdatLeft > 0 {
                let count = min(mdatLeft, buffer.count)
                guard count > 0 else { return }
                try write(buffer.prefix(count))
                consume(count)
                mdatLeft -= count
                if mdatLeft == 0 { commit() }
                continue
            }
            guard let header = FMP4.header(buffer) else { return }
            guard header.size >= header.headerSize else { throw FMP4.Malformed() }
            if header.type == "mdat" {
                try write(buffer.prefix(header.headerSize))
                consume(header.headerSize)
                mdatLeft = header.size - header.headerSize
                if mdatLeft == 0 { commit() }
                continue
            }
            guard header.size <= Self.largestBox else { throw FMP4.Malformed() }
            guard buffer.count >= header.size else { return }
            let at = streamOffset
            let box = [UInt8](buffer.prefix(header.size))
            consume(header.size)
            try handle(header.type, box, at: at)
        }
    }

    /// Drops anything past the last whole fragment and closes the file.
    func close() {
        try? file.truncate(atOffset: checkpoint.length)
        try? file.close()
    }

    private func handle(_ type: String, _ box: [UInt8], at offset: Int64) throws {
        switch type {
        case "ftyp":
            if !resuming { try write(box) }
        case "moov":
            let tracks = try FMP4.tracks(moov: box)
            if resuming {
                // A restart has to be the same transcode to be stitched on: same tracks, same clocks.
                guard tracks.map({ [$0.id, $0.timescale] }) == checkpoint.tracks.map({ [$0.id, $0.timescale] }) else { throw FMP4.Malformed() }
            } else {
                checkpoint.tracks = tracks
                try write(box)
            }
        case "moof":
            var moof = box
            fragment = try FMP4.shift(moof: &moof, offsets: offsets, sequenceOffset: sequenceOffset,
                                      moved: Int64(length) - offset, tracks: checkpoint.tracks)
            try write(moof)
        default:
            // mfra, sidx, free: indexes into a stream that is no longer the file.
            break
        }
    }

    private func commit() {
        guard let fragment else { return }
        self.fragment = nil
        for (id, span) in fragment.tracks {
            guard let i = checkpoint.tracks.firstIndex(where: { $0.id == id }) else { continue }
            checkpoint.tracks[i].end = span.start + span.duration
            checkpoint.tracks[i].lastDuration = span.last
        }
        checkpoint.length = length
        checkpoint.nextSequence = fragment.sequence + 1
    }

    private func write(_ bytes: some DataProtocol) throws {
        try file.write(contentsOf: bytes)
        length += UInt64(bytes.count)
    }

    private func consume(_ count: Int) {
        buffer.removeFirst(count)
        streamOffset += Int64(count)
    }
}
