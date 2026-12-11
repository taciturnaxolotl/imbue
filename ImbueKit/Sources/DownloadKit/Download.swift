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

    let audio: Int?
    let burnInSubtitle: Int?
    /// The source as the saved file plays: the original's, or the single-audio MP4 a transcode made of it.
    var mediaSource: MediaSource?
    var fileName = "media"
    var sidecars: [Sidecar] = []
    var segments: [MediaSegment] = []
    var checkpoint = TranscodeCheckpoint()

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

    /// How much of the item the file holds so far, 0...1, judged by the media time a transcode has covered.
    var transcodedFraction: Double {
        guard let runtime = item.runtime, runtime > 0 else { return 0 }
        return min(checkpoint.resumeTime / runtime, 1)
    }

    /// The watched downloads to delete, oldest first, for `needed` more bytes to fit under `limit`;
    /// nil when deleting every one of them still isn't enough.
    static func evictions(from downloads: [Download], needed: Int64, limit: Int64) -> [Item.ID]? {
        var used = downloads.reduce(0) { $0 + $1.bytesOnDisk }
        var evicted: [Item.ID] = []
        for download in downloads.filter(\.isWatched).sorted(by: { $0.addedAt < $1.addedAt }) where used + needed > limit {
            used -= download.bytesOnDisk
            evicted.append(download.id)
        }
        return used + needed <= limit ? evicted : nil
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
    /// The most downloads may take, in bytes, deleting watched ones to make room; nil for no limit.
    public var storageLimit: Int64?
    /// How many unwatched episodes a kept series holds.
    public var keptEpisodes = 3

    public init() {}

    public static let defaultsKey = "downloadSettings"
}

/// Everything about downloads that outlives a launch, saved as one JSON file.
struct DownloadIndex: Codable {
    /// Where a download's playback got to while the server couldn't be told.
    struct Unsynced: Codable, Hashable {
        let position: TimeInterval
        let played: Bool
    }

    var downloads: [Download] = []
    var unsynced: [Item.ID: Unsynced] = [:]
    /// Series whose next unwatched episodes are kept downloaded.
    var keptSeries: Set<Item.ID> = []
}

public enum DownloadError: Error, LocalizedError {
    case noMedia
    case overStorageLimit
    case noSpace
    case endedEarly

    public var errorDescription: String? {
        switch self {
        case .noMedia: "The server has no file for this."
        case .overStorageLimit: "There isn't room for this under the downloads storage limit."
        case .noSpace: "There isn't enough free space on this device."
        case .endedEarly: "The server stopped the transcode early."
        }
    }
}
