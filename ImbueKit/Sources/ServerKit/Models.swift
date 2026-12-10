import Foundation

/// Jellyfin counts time in 100 ns ticks.
public enum Ticks {
    public static let perSecond: Double = 10_000_000

    public static func seconds(_ ticks: Int64) -> TimeInterval { Double(ticks) / perSecond }
    public static func ticks(_ seconds: TimeInterval) -> Int64 { Int64((seconds * perSecond).rounded()) }
}

public struct ServerInfo: Codable, Sendable, Hashable {
    public let id: String
    public let serverName: String
    public let version: String
}

public struct User: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
}

public struct UserData: Codable, Sendable, Hashable {
    public var playbackPositionTicks: Int64?
    public var playedPercentage: Double?
    public var unplayedItemCount: Int?
    public var played: Bool?
    public var isFavorite: Bool?

    public init(playbackPositionTicks: Int64? = nil, playedPercentage: Double? = nil, unplayedItemCount: Int? = nil,
                played: Bool? = nil, isFavorite: Bool? = nil) {
        self.playbackPositionTicks = playbackPositionTicks
        self.playedPercentage = playedPercentage
        self.unplayedItemCount = unplayedItemCount
        self.played = played
        self.isFavorite = isFavorite
    }

    public var resumePosition: TimeInterval? {
        guard let ticks = playbackPositionTicks, ticks > 0 else { return nil }
        return Ticks.seconds(ticks)
    }
}

public struct Item: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case movie = "Movie"
        case series = "Series"
        case season = "Season"
        case episode = "Episode"
        case boxSet = "BoxSet"
        case folder = "Folder"
        case collectionFolder = "CollectionFolder"
        case userView = "UserView"
        case video = "Video"
        case musicVideo = "MusicVideo"
        case trailer = "Trailer"
        case other

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }

        public var isPlayable: Bool {
            switch self {
            case .movie, .episode, .video, .musicVideo, .trailer: true
            default: false
            }
        }
    }

    public let id: String
    public let name: String
    public let type: Kind
    public var overview: String?
    public var taglines: [String]?
    public var genres: [String]?
    public var productionYear: Int?
    public var premiereDate: Date?
    public var runTimeTicks: Int64?
    public var communityRating: Double?
    public var criticRating: Double?
    public var officialRating: String?
    public var collectionType: String?
    public var isFolder: Bool?
    public var childCount: Int?
    public var seriesID: String?
    public var seriesName: String?
    public var seasonID: String?
    public var seasonName: String?
    public var indexNumber: Int?
    public var parentIndexNumber: Int?
    public var primaryImageAspectRatio: Double?
    public var imageTags: [String: String]?
    public var backdropImageTags: [String]?
    public var parentBackdropItemID: String?
    public var parentBackdropImageTags: [String]?
    public var seriesPrimaryImageTag: String?
    public var seriesThumbImageTag: String?
    public var parentLogoItemID: String?
    public var parentLogoImageTag: String?
    public var parentThumbItemID: String?
    public var parentThumbImageTag: String?
    public var userData: UserData?
    public var mediaSources: [MediaSource]?
    public var remoteTrailers: [MediaURL]?

    /// A stub that names an item before it's fetched, e.g. to navigate to an episode's series.
    public init(id: String, name: String, type: Kind) {
        self.id = id
        self.name = name
        self.type = type
    }

    public var runtime: TimeInterval? { runTimeTicks.map(Ticks.seconds) }

    /// "S1:E4" for episodes, nil otherwise.
    public var episodeLabel: String? {
        guard type == .episode, let episode = indexNumber else { return nil }
        return parentIndexNumber.map { "S\($0):E\(episode)" } ?? "E\(episode)"
    }
}

public struct MediaURL: Codable, Sendable, Hashable {
    public var url: String?
    public var name: String?
}

public struct Page<Element: Sendable & Decodable>: Sendable, Decodable {
    public let items: [Element]
    public let totalRecordCount: Int
    public let startIndex: Int?

    public init(items: [Element], totalRecordCount: Int, startIndex: Int?) {
        self.items = items
        self.totalRecordCount = totalRecordCount
        self.startIndex = startIndex
    }
}

public struct MediaSource: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var name: String?
    public var path: String?
    public var container: String?
    public var size: Int64?
    public var bitrate: Int?
    public var runTimeTicks: Int64?
    public var supportsDirectPlay: Bool?
    public var supportsDirectStream: Bool?
    public var mediaStreams: [MediaStream]?
    public var defaultAudioStreamIndex: Int?
    public var defaultSubtitleStreamIndex: Int?
    public var transcodingURL: String?

    public var streams: [MediaStream] { mediaStreams ?? [] }
    public func streams(_ kind: MediaStream.Kind) -> [MediaStream] { streams.filter { $0.type == kind } }
}

public struct MediaStream: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case video = "Video"
        case audio = "Audio"
        case subtitle = "Subtitle"
        case other

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    public let index: Int
    public let type: Kind
    public var codec: String?
    public var language: String?
    public var title: String?
    public var displayTitle: String?
    public var isDefault: Bool?
    public var isForced: Bool?
    public var isHearingImpaired: Bool?
    public var isExternal: Bool?
    public var deliveryMethod: String?
    public var deliveryURL: String?
    public var channels: Int?
    public var width: Int?
    public var height: Int?
    public var videoRangeType: String?
    public var audioSpatialFormat: String?
    public var channelLayout: String?
    public var bitRate: Int?
    public var realFrameRate: Double?
    public var averageFrameRate: Double?

    public var id: Int { index }
    /// Embedded picture subtitles (PGS, VobSub, DVB), which a transcode has to burn in.
    public var isBitmapSubtitle: Bool {
        isExternal != true && DeviceProfile.bitmapSubtitles.contains(codec?.lowercased() ?? "")
    }
    public var label: String { displayTitle ?? title ?? language ?? codec ?? "Track \(index)" }
}
