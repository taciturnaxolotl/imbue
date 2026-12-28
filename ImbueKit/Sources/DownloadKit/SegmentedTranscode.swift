import Foundation

/// A transcode fetched as its HLS segments, one background download each in order, appended into one MP4 as they
/// land. A segment goes in once the next is here, so the tail a restarted transcode repeats can be cut from it.
struct SegmentedTranscode: Codable, Sendable, Hashable {
    struct Part: Codable, Sendable, Hashable {
        /// As the playlist gives it, relative to the playlist.
        let uri: String
        /// Seconds of media; none for the init segment.
        let duration: TimeInterval
    }

    /// Seconds per segment: few enough segments that background launches aren't throttled, about 45 an hour.
    static let segmentLength = 60

    /// The init segment, then each media segment.
    let parts: [Part]
    /// The sizes of the parts fetched so far, which are always the first ones.
    private(set) var fetched: [Int64] = []
    /// How many parts, from the first, are in the file, and its length with them.
    private(set) var appended = 0
    private(set) var length: Int64 = 0
    /// Segments fetched again for ending short; a second short one is kept, gap and all.
    private(set) var refetched: Set<Int> = []

    /// Reads an HLS media playlist whose segments are fMP4 behind an init segment.
    init(playlist: String) throws {
        var parts: [Part] = []
        var duration: TimeInterval?
        for line in playlist.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if line.hasPrefix("#EXT-X-MAP:") {
                guard parts.isEmpty, let uri = line.split(separator: "URI=\"").dropFirst().first?.split(separator: "\"").first else {
                    throw DownloadError.unreadablePlaylist
                }
                parts.append(Part(uri: String(uri), duration: 0))
            } else if line.hasPrefix("#EXTINF:") {
                duration = TimeInterval(line.dropFirst(8).prefix { $0 != "," })
            } else if !line.hasPrefix("#") {
                guard !parts.isEmpty, let seconds = duration else { throw DownloadError.unreadablePlaylist }
                parts.append(Part(uri: line, duration: seconds))
                duration = nil
            }
        }
        guard parts.count > 1 else { throw DownloadError.unreadablePlaylist }
        self.parts = parts
    }

    static func file(_ part: Int) -> String { "part-\(part).mp4" }

    static func part(of file: String) -> Int? {
        file.hasPrefix("part-") && file.hasSuffix(".mp4") ? Int(file.dropFirst(5).dropLast(4)) : nil
    }

    /// The part to fetch next; nil once all are here.
    var next: Int? { fetched.count < parts.count ? fetched.count : nil }
    var isComplete: Bool { appended == parts.count }
    var receivedBytes: Int64 { fetched.reduce(0, +) }

    /// The fetched media segments' bytes per second of media, over the whole runtime; nil before the first.
    var expectedBytes: Int64? {
        let media = fetched.indices.dropFirst()
        let seconds = media.reduce(0) { $0 + parts[$1].duration }
        guard seconds > 0 else { return nil }
        let bytes = media.reduce(0) { $0 + fetched[$1] }
        return fetched[0] + Int64(Double(bytes) / seconds * parts.reduce(0) { $0 + $1.duration })
    }

    /// Takes in a part that landed, if it is the one expected.
    mutating func landed(_ part: Int, bytes: Int64) {
        if part == next { fetched.append(bytes) }
    }

    /// Forgets the fetched parts from the first that is neither in the file nor on disk, as after a crash.
    mutating func forgetMissing(exists: (Int) -> Bool) {
        if let missing = (appended..<fetched.count).first(where: { !exists($0) }) { fetched.removeLast(fetched.count - missing) }
    }

    /// Forgets everything, the file being gone.
    mutating func restart() {
        fetched = []
        appended = 0
        length = 0
        refetched = []
    }

    /// Forgets the parts not yet in the file, for one of them being no segment at all; false the second time at one place.
    mutating func fetchAgain() -> Bool {
        guard refetched.insert(appended).inserted else { return false }
        fetched.removeLast(fetched.count - appended)
        return true
    }

    /// Fetches the parts not yet in the file afresh, as many times over as it takes.
    mutating func forgetUnappended() {
        fetched.removeLast(fetched.count - appended)
        refetched = []
    }

    /// Appends to `file` every part that can go in now, deleting each once it is in. A segment that ends well short
    /// of the next is forgotten, with those after it, to be fetched again.
    mutating func append(into file: URL, part url: (Int) -> URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        // Anything past the recorded length is a part that went in before a crash took its record.
        try handle.truncate(atOffset: UInt64(length))
        try handle.seek(toOffset: 0)
        var defaults = appended > 0 ? try FMP4.defaultDurations(initSegment: [UInt8](handle.read(upToCount: Int(fetched[0])) ?? Data())) : [:]
        try handle.seekToEnd()

        var next: FMP4.Segment?
        while appended < fetched.count, appended == 0 || appended == parts.count - 1 || appended + 1 < fetched.count {
            let pieces: [ArraySlice<UInt8>]
            if appended == 0 {
                let bytes = try Self.read(url(0))
                defaults = try FMP4.defaultDurations(initSegment: bytes)
                pieces = [bytes[...]]
            } else {
                let segment = try next ?? FMP4.Segment(Self.read(url(appended)), defaultDurations: defaults)
                next = appended + 1 < fetched.count ? try FMP4.Segment(Self.read(url(appended + 1)), defaultDurations: defaults) : nil
                if let next, segment.endsShort(of: next.starts), refetched.insert(appended).inserted {
                    for part in appended..<fetched.count { try? FileManager.default.removeItem(at: url(part)) }
                    fetched.removeLast(fetched.count - appended)
                    break
                }
                pieces = try segment.assembled(sequence: UInt32(appended), before: next?.starts ?? [:])
            }
            for piece in pieces { try handle.write(contentsOf: piece) }
            length += pieces.reduce(0) { $0 + Int64($1.count) }
            try? FileManager.default.removeItem(at: url(appended))
            appended += 1
        }
    }

    private static func read(_ url: URL) throws -> [UInt8] { [UInt8](try Data(contentsOf: url)) }
}
