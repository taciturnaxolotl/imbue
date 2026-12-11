import Foundation
import ServerKit

/// How much of an item a download keeps. The presets are ceilings: an original already under one is fetched as is.
public enum DownloadQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case original
    case high
    case medium
    case travel

    public var id: Self { self }

    public var title: String {
        switch self {
        case .original: "Original"
        case .high: "High"
        case .medium: "Medium"
        case .travel: "Travel"
        }
    }

    public var summary: String {
        switch self {
        case .original: "The file as it is on the server"
        case .high: "1080p, about 6 Mb/s"
        case .medium: "720p, about 3 Mb/s"
        case .travel: "540p, about 1.2 Mb/s"
        }
    }

    /// Runtime times the ceiling's bitrates, for an item whose media sources aren't known; nil for the original.
    public func estimatedBytes(runtime: TimeInterval) -> Int64? {
        ceiling.map { Int64(Double($0.videoBitrate + $0.audioBitrate) * runtime / 8) }
    }

    /// The transcode ceiling; nil for the original.
    var ceiling: (maxWidth: Int, videoBitrate: Int, audioBitrate: Int)? {
        switch self {
        case .original: nil
        case .high: (1920, 6_000_000, 192_000)
        case .medium: (1280, 3_000_000, 128_000)
        case .travel: (960, 1_200_000, 96_000)
        }
    }
}

/// What a download of one source at one quality fetches, and about how big it comes out.
public struct DownloadPlan: Codable, Sendable, Hashable {
    public enum Fetch: Codable, Sendable, Hashable {
        /// The server's file, lossless and never bigger than the ceiling it was chosen under.
        case original
        case transcode(FileTranscode)
    }

    /// An original this much over a ceiling's bitrate still beats a transcode to it.
    static let slack = 1.1
    /// AAC 5.1 for a surround source at `high`; ffmpeg's E-AC-3 refuses Jellyfin's bitrate cap and runs at 768 kb/s.
    static let surroundBitrate = 384_000

    public let mediaSourceID: MediaSource.ID
    public let fetch: Fetch
    /// `original` was asked for but this user may not download originals, so it is `high` instead.
    public let fellBack: Bool
    /// Runtime times bitrate, or the original's size; nil when neither is known.
    public let estimatedBytes: Int64?

    public init(_ quality: DownloadQuality, source: MediaSource, runtime: TimeInterval?, canDownloadOriginal: Bool,
                audio: Int? = nil, burnInSubtitle: Int? = nil) {
        mediaSourceID = source.id
        fellBack = quality == .original && !canDownloadOriginal
        let seconds = runtime
        let original = source.size ?? zip(source.bitrate, seconds).map { Int64(Double($0) * $1 / 8) }
        guard let ceiling = (fellBack ? .high : quality).ceiling else {
            (fetch, estimatedBytes) = (.original, original)
            return
        }
        let track = source.streams(.audio).first { $0.index == audio } ?? source.audioStream
        let surround = ceiling.maxWidth >= 1920 && (track?.channels ?? 2) > 2
        let audioBitrate = surround ? Self.surroundBitrate : ceiling.audioBitrate
        let fits = source.bitrate.map { Double($0) <= Double(ceiling.videoBitrate + audioBitrate) * Self.slack } ?? false
        if canDownloadOriginal, burnInSubtitle == nil, fits {
            (fetch, estimatedBytes) = (.original, original)
            return
        }
        let transcode = FileTranscode(maxWidth: ceiling.maxWidth, videoBitrate: min(ceiling.videoBitrate, source.bitrate ?? .max),
                                      audioBitrate: audioBitrate, audioChannels: surround ? 6 : 2,
                                      audioStreamIndex: track?.index, burnInSubtitle: burnInSubtitle)
        fetch = .transcode(transcode)
        estimatedBytes = seconds.map { Int64(Double(transcode.bitrate) * $0 / 8) }
    }

    public var isOriginal: Bool { fetch == .original }
}

private func zip<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
