import Foundation
import ServerKit

/// One item kept, or being fetched, for offline playback.
public struct Download: Codable, Sendable, Identifiable, Hashable {
    public enum State: Codable, Sendable, Hashable {
        case queued
        case downloading(progress: Double)
        case paused
        case failed(String)
        case completed
        /// Finished once, but the file is gone: tvOS keeps downloads in Caches, which the system purges.
        case missing
    }

    /// A subtitle saved next to the media, numbered as `mediaSource` numbers it.
    struct Sidecar: Codable, Sendable, Hashable {
        let streamIndex: Int
        let file: String
        let name: String
        let language: String?
    }

    /// The item as it was fetched, to show offline; its user data follows playback of the download.
    public internal(set) var item: Item
    /// The quality asked for; `plan` says what it came to.
    public let quality: DownloadQuality
    public internal(set) var state = State.queued
    /// Set once the download has started.
    public internal(set) var plan: DownloadPlan?
    public internal(set) var bytesOnDisk: Int64 = 0
    public let addedAt: Date
    /// Smoothed transfer speed over a few seconds; nil when nothing is arriving.
    public internal(set) var bytesPerSecond: Double?

    let audio: Int?
    let burnInSubtitle: Int?
    /// The source as the saved file plays: the original's, or the single-audio MP4 a transcode made of it.
    var mediaSource: MediaSource?
    var fileName = "media"
    var sidecars: [Sidecar] = []
    var segments: [MediaSegment] = []
    /// A transcode's segments, once its playlist is read.
    var transcode: SegmentedTranscode?
    /// What the transfer in flight has fetched: all of an original so far, or the segment arriving.
    var inFlightBytes: Int64 = 0
    /// Transfer speed over the last minute, waits for the server included.
    var averageBytesPerSecond: Double?

    /// The transfer's live figures are left out: they are measured afresh each launch.
    enum CodingKeys: String, CodingKey {
        case item, quality, state, plan, bytesOnDisk, addedAt, audio, burnInSubtitle, mediaSource, fileName, sidecars, segments, transcode
    }

    init(item: Item, quality: DownloadQuality, audio: Int?, burnInSubtitle: Int?, addedAt: Date = .now) {
        self.item = item
        self.quality = quality
        self.audio = audio
        self.burnInSubtitle = burnInSubtitle
        self.addedAt = addedAt
    }

    public var id: Item.ID { item.id }
    public var isWatched: Bool { item.userData?.played == true }
    public var progress: Double? {
        if case .downloading(let progress) = state { progress } else { nil }
    }

    /// Bytes taken on the disk, those of the transfer in flight included.
    var bytesHere: Int64 { state == .completed ? bytesOnDisk : max(bytesOnDisk, bytesReceived) }

    /// Bytes fetched so far.
    public var bytesReceived: Int64 {
        state == .completed ? bytesOnDisk : (transcode?.receivedBytes ?? 0) + inFlightBytes
    }

    /// The best current guess at the finished size: the original's, or what a transcode's segments so far come to.
    public var expectedBytes: Int64? {
        state == .completed ? bytesOnDisk : transcode?.expectedBytes ?? plan?.estimatedBytes ?? item.runtime.flatMap(quality.estimatedBytes)
    }

    /// How long until it finishes, at the speed of the last minute.
    public var timeRemaining: TimeInterval? {
        guard let averageBytesPerSecond, averageBytesPerSecond > 0, let expectedBytes else { return nil }
        return Double(max(0, expectedBytes - bytesReceived)) / averageBytesPerSecond
    }

    /// The share fetched, 0...1, as far as the expected size tells.
    var fetchedFraction: Double {
        guard let expectedBytes, expectedBytes > 0 else { return 0 }
        return min(Double(bytesReceived) / Double(expectedBytes), 1)
    }

    mutating func clearSpeed() {
        bytesPerSecond = nil
        averageBytesPerSecond = nil
    }

    /// Bytes still to come for a download that is to finish; nothing for a finished, failed or purged one.
    var remainingBytes: Int64 {
        switch state {
        case .queued, .downloading, .paused: max(0, (expectedBytes ?? 0) - bytesReceived)
        case .completed, .failed, .missing: 0
        }
    }
}

/// How much of a list of episodes, such as a season, is downloaded or on its way.
public struct SeasonDownloadState: Sendable, Hashable {
    public let total: Int
    public let completed: Int
    /// Here but not finished: queued, running, paused, failed or purged.
    public let pending: Int
    /// The share fetched, counting the progress of running downloads, 0...1.
    public let fraction: Double

    /// Not downloaded nor on their way.
    public var remaining: Int { total - completed - pending }
    public var isEmpty: Bool { completed + pending == 0 }
    public var isComplete: Bool { total > 0 && completed == total }
}

public struct DownloadSettings: StoredSettings, Sendable, Equatable {
    /// What a download asks for unless told otherwise.
    public var quality = DownloadQuality.medium
    /// Download over cellular, hotspots and Low Data Mode too, not only Wi-Fi.
    public var allowsCellular = false
    /// The most downloads may take, deleting watched ones to make room.
    public var storageLimit = StorageLimit.automatic
    /// How many unwatched episodes a kept series holds.
    public var keptEpisodes = 3

    public init() {}

    public static let defaultsKey = "downloadSettings"

    public static func migrate(_ saved: inout [String: Any]) {
        guard !(saved["storageLimit"] is [String: Any]) else { return }
        let legacy = StorageLimit(legacyBytes: (saved["storageLimit"] as? NSNumber)?.int64Value)
        saved["storageLimit"] = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy))
    }
}

/// Everything about downloads that outlives a launch, saved as one JSON file.
struct DownloadIndex: Codable {
    var downloads: [Download] = []
    /// Series whose next unwatched episodes are kept downloaded.
    var keptSeries: Set<Item.ID> = []
}

extension DownloadIndex {
    private struct Lenient: Decodable {
        let download: Download?
        init(from decoder: any Decoder) throws { download = try? Download(from: decoder) }
    }

    /// One entry that can't be read costs only itself.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        downloads = try values.decode([Lenient].self, forKey: .downloads).compactMap(\.download)
        keptSeries = try values.decodeIfPresent(Set<Item.ID>.self, forKey: .keptSeries) ?? []
    }
}

public enum DownloadError: Error, LocalizedError {
    case noMedia
    case overStorageLimit
    case noSpace
    case unreadablePlaylist

    public var errorDescription: String? {
        switch self {
        case .noMedia: "The server has no file for this."
        case .overStorageLimit: "There isn't room for this under the downloads storage limit."
        case .noSpace: "There isn't enough free space on this device."
        case .unreadablePlaylist: "The server's transcode playlist couldn't be read."
        }
    }
}
