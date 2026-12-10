import Foundation

/// A stretch of an item the server marked as skippable: an intro, recap, credits and the like.
public struct MediaSegment: Decodable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Decodable, Sendable, LenientDecodable {
        case intro = "Intro"
        case outro = "Outro"
        case recap = "Recap"
        case preview = "Preview"
        case commercial = "Commercial"
        /// Jellyfin's `Unknown`, and anything newer than this client.
        case other
    }

    public let id: String
    public let type: Kind
    let startTicks: Int64
    let endTicks: Int64

    public var start: TimeInterval { Ticks.seconds(startTicks) }
    public var end: TimeInterval { Ticks.seconds(endTicks) }

    public func contains(_ time: TimeInterval) -> Bool { start <= time && time < end }

    public var skipTitle: String {
        switch type {
        case .intro: "Skip Intro"
        case .outro: "Skip Credits"
        case .recap: "Skip Recap"
        case .preview: "Skip Preview"
        case .commercial: "Skip Ad"
        case .other: "Skip"
        }
    }
}

extension JellyfinClient {
    /// The item's skippable segments, in start order. Only servers with a segment provider (such as the
    /// Intro Skipper plugin) have any; servers before 10.10 answer 404.
    public func mediaSegments(for id: Item.ID) async throws -> [MediaSegment] {
        try await transport.get("MediaSegments/\(id)", as: Page<MediaSegment>.self).items.filter { $0.type != .other && $0.end > $0.start }.sorted { $0.start < $1.start }
    }
}
