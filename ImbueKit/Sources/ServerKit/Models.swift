import Foundation

/// Jellyfin counts time in 100 ns ticks.
enum Ticks {
    static let perSecond: Double = 10_000_000

    static func seconds(_ ticks: Int64) -> TimeInterval { Double(ticks) / perSecond }
    static func ticks(_ seconds: TimeInterval) -> Int64 { Int64((seconds * perSecond).rounded()) }
}

/// A wire string decoded as an enum, with anything newer than this client landing on `other`.
public protocol LenientDecodable: RawRepresentable<String>, Decodable {
    static var other: Self { get }
}

extension LenientDecodable {
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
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
    public var lastPlayedDate: Date?

    public init(playbackPositionTicks: Int64? = nil, playedPercentage: Double? = nil, unplayedItemCount: Int? = nil,
                played: Bool? = nil, isFavorite: Bool? = nil) {
        self.playbackPositionTicks = playbackPositionTicks
        self.playedPercentage = playedPercentage
        self.unplayedItemCount = unplayedItemCount
        self.played = played
        self.isFavorite = isFavorite
    }

    public var resumePosition: TimeInterval? {
        get {
            guard let ticks = playbackPositionTicks, ticks > 0 else { return nil }
            return Ticks.seconds(ticks)
        }
        set { playbackPositionTicks = newValue.map(Ticks.ticks) }
    }
}

public struct Item: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, LenientDecodable {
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

        public var isPlayable: Bool {
            switch self {
            case .movie, .episode, .video, .musicVideo, .trailer: true
            default: false
            }
        }

        public var isTV: Bool { [.episode, .series, .season].contains(self) }

        /// Episodes and seasons, which have a series above them.
        public var belongsToSeries: Bool { self == .episode || self == .season }

        /// Titles the server can suggest alike ones for.
        public var hasSimilar: Bool { [.movie, .series, .video].contains(self) }

        /// Playable things and shows get a detail page; containers get a grid.
        public var hasDetailPage: Bool { isPlayable || self == .series || self == .season }
    }

    public enum CollectionType: String, Codable, Sendable, LenientDecodable {
        case movies
        case tvShows = "tvshows"
        case homeVideos = "homevideos"
        case other
    }

    public let id: String
    /// The server the item came from, as Jellyfin stamps every item. IDs are hashes of paths, so the same id
    /// can name different items on two servers; this tells them apart.
    public var serverID: String?
    public let name: String
    public let type: Kind
    public var overview: String?
    public var taglines: [String]?
    public var genres: [String]?
    public var productionYear: Int?
    public var premiereDate: Date?
    public var dateCreated: Date?
    public var runTimeTicks: Int64?
    public var communityRating: Double?
    public var criticRating: Double?
    public var officialRating: String?
    public var collectionType: CollectionType?
    public var childCount: Int?
    /// Everything under it, such as a show's episodes across its seasons; only known once the full item is fetched.
    public var recursiveItemCount: Int?
    public var seriesID: String?
    public var seriesName: String?
    public var seasonID: String?
    public var seasonName: String?
    public var indexNumber: Int?
    public var parentIndexNumber: Int?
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
    /// Whether the signed-in user may delete it from the server; only known once the full item is fetched.
    public var canDelete: Bool?

    /// A stub that names an item before it's fetched, e.g. to navigate to an episode's series.
    public init(id: String, name: String, type: Kind, serverID: String? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.serverID = serverID
    }

    /// The item wherever it came from; unique across servers where `id` alone may not be.
    public var ref: ItemRef { ItemRef(serverID: serverID, id: id) }

    public var runtime: TimeInterval? { runTimeTicks.map(Ticks.seconds) }

    /// How far through an unfinished item the viewer is, 0...1; nil when unstarted or played.
    public var playedFraction: Double? {
        guard userData?.played != true else { return nil }
        if let percent = userData?.playedPercentage, percent > 0 { return min(percent / 100, 1) }
        guard let position = userData?.resumePosition, let runtime, runtime > 0 else { return nil }
        return min(position / runtime, 1)
    }

    /// What's left after the resume point; nil when there is no resume point.
    public var remaining: TimeInterval? {
        guard let runtime, let position = userData?.resumePosition, runtime > position else { return nil }
        return runtime - position
    }

    /// Never started: no resume point and not played; for a show or season, any episode still unplayed.
    public var isUnwatched: Bool {
        if type == .series || type == .season { return (userData?.unplayedItemCount ?? 0) > 0 }
        return type.isPlayable && userData?.played != true && userData?.resumePosition == nil
    }

    /// Season 0, where servers file a show's extras.
    public var isSpecials: Bool { type == .season && indexNumber == 0 }

    /// Season then episode number, Specials after the rest, for putting episodes in airing order.
    public var airingOrder: [Int] {
        [parentIndexNumber == 0 ? .max : parentIndexNumber ?? 0, indexNumber ?? 0]
    }

    /// The episode to play next among `episodes`: the first one started, else the first unplayed, else the first.
    public static func next(in episodes: [Item]) -> Item? {
        episodes.first { $0.playedFraction != nil } ?? episodes.first { $0.userData?.played != true } ?? episodes.first
    }

    /// The episode airing right after this one, watched or not. Regular episodes never lead into Specials.
    public func following(in episodes: [Item]) -> Item? {
        guard type == .episode, parentIndexNumber != nil, indexNumber != nil else { return nil }
        return episodes
            .filter { $0.indexNumber != nil && ($0.parentIndexNumber == 0) == (parentIndexNumber == 0) }
            .filter { airingOrder.lexicographicallyPrecedes($0.airingOrder) }
            .min { $0.airingOrder.lexicographicallyPrecedes($1.airingOrder) }
    }

    /// A stub of the series above an episode or season, to navigate to.
    public var series: Item? {
        guard type.belongsToSeries, let seriesID else { return nil }
        return Item(id: seriesID, name: seriesName ?? "Series", type: .series, serverID: serverID)
    }

    /// Whether the item has art of its own of this kind, without the parent fallbacks `imageURL` makes.
    public func hasImage(_ kind: ImageKind) -> Bool {
        kind == .backdrop ? backdropImageTags?.isEmpty == false : imageTags?[kind.rawValue] != nil
    }
}

/// An item named by its server and id. The server is nil for items saved before servers were recorded.
public struct ItemRef: Codable, Sendable, Hashable {
    public var serverID: String?
    public var id: Item.ID

    public init(serverID: String?, id: Item.ID) {
        self.serverID = serverID
        self.id = id
    }
}

/// A per-user flag on an item, set and cleared through its own endpoint.
public enum UserFlag: Sendable {
    case played, favorite

    public var field: WritableKeyPath<UserData, Bool?> {
        switch self {
        case .played: \.played
        case .favorite: \.isFavorite
        }
    }

    var path: String {
        switch self {
        case .played: "UserPlayedItems"
        case .favorite: "UserFavoriteItems"
        }
    }
}

public struct MediaURL: Codable, Sendable, Hashable {
    public var url: String?
}

public struct Page<Element: Sendable & Decodable>: Sendable, Decodable {
    public let items: [Element]
    public let totalRecordCount: Int
}

public struct MediaSource: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var path: String?
    /// "mkv", or a list like "mov,mp4,m4a" for formats ffprobe names together.
    public var container: String?
    public var size: Int64?
    public var bitrate: Int?
    public var mediaStreams: [MediaStream]?
    public var defaultAudioStreamIndex: Int?
    public var defaultSubtitleStreamIndex: Int?
    public var transcodingURL: String?

    public var streams: [MediaStream] { mediaStreams ?? [] }
    public func streams(_ kind: MediaStream.Kind) -> [MediaStream] { streams.filter { $0.type == kind } }

    public var videoStream: MediaStream? { streams(.video).first }

    /// The default audio track, else the first.
    public var audioStream: MediaStream? {
        streams(.audio).first { $0.index == defaultAudioStreamIndex } ?? streams(.audio).first
    }
}

public struct MediaStream: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, LenientDecodable {
        case video = "Video"
        case audio = "Audio"
        case subtitle = "Subtitle"
        case other
    }

    /// How a subtitle reaches the client, as the server decided it.
    public enum Delivery: String, Codable, Sendable, LenientDecodable {
        case encode = "Encode"
        case embed = "Embed"
        case external = "External"
        case hls = "Hls"
        case drop = "Drop"
        case other
    }

    public internal(set) var index: Int
    public let type: Kind
    public var codec: String?
    public var language: String?
    public var title: String?
    public var displayTitle: String?
    public var isExternal: Bool?
    public var deliveryMethod: Delivery?
    public var deliveryURL: String?
    public var channels: Int?
    public var width: Int?
    public var height: Int?
    public var videoRangeType: String?
    public var audioSpatialFormat: String?
    public var channelLayout: String?
    public var realFrameRate: Double?
    public var averageFrameRate: Double?

    public var id: Int { index }
    /// Embedded picture subtitles (PGS, VobSub, DVB), which a transcode has to burn in.
    public var isBitmapSubtitle: Bool {
        isExternal != true && DeviceProfile.bitmapSubtitles.contains(codec?.lowercased() ?? "")
    }
    public var label: String { displayTitle ?? title ?? language ?? codec ?? "Track \(index)" }
}
