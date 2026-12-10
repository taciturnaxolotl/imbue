import Foundation

public struct SidecarSubtitle: Sendable, Hashable {
    /// Jellyfin's stream index, used when reporting the selection back.
    public let streamIndex: Int
    public let url: URL
    public let name: String
    public let language: String?
}

/// Everything the player needs to direct play one item, and to report on it.
public struct PlaybackPlan: Sendable {
    public let item: Item
    public let mediaSource: MediaSource
    public let streamURL: URL
    /// Sent by the engine on every range fetch, so the token never sits in a url.
    public let headers: [String: String]
    public let playSessionID: String?
    public let startPosition: TimeInterval?
    public let sidecarSubtitles: [SidecarSubtitle]

    /// The ffmpeg stream index for a Jellyfin stream index. Jellyfin numbers external subtitles in the
    /// same sequence (first on current servers) and can leave gaps where a library hides embedded
    /// subtitles, so only the externals numbered below a stream shift it.
    public func containerIndex(of jellyfinIndex: Int) -> Int? {
        let streams = mediaSource.streams
        guard let stream = streams.first(where: { $0.index == jellyfinIndex }), stream.isExternal != true else { return nil }
        return jellyfinIndex - streams.count { $0.isExternal == true && $0.index < jellyfinIndex }
    }

    public var defaultAudioStream: MediaStream? {
        let audio = mediaSource.streams(.audio)
        return audio.first { $0.index == mediaSource.defaultAudioStreamIndex } ?? audio.first
    }

    public var defaultSubtitleStream: MediaStream? {
        mediaSource.defaultSubtitleStreamIndex.flatMap { index in mediaSource.streams.first { $0.index == index } }
    }
}

public struct PlaybackProgress: Encodable, Sendable {
    public enum Kind: Sendable { case start, progress, stop }

    let itemID: String
    let mediaSourceID: String
    let playSessionID: String?
    let positionTicks: Int64
    let isPaused: Bool
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?
    let canSeek = true
    let playMethod = "DirectPlay"

    public init(plan: PlaybackPlan, position: TimeInterval, isPaused: Bool, audioStreamIndex: Int?, subtitleStreamIndex: Int?) {
        itemID = plan.item.id
        mediaSourceID = plan.mediaSource.id
        playSessionID = plan.playSessionID
        positionTicks = Ticks.ticks(max(0, position))
        self.isPaused = isPaused
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }
}

extension JellyfinClient {
    public func playbackPlan(for item: Item, mediaSourceID: String? = nil, startPosition: TimeInterval? = nil) async throws -> PlaybackPlan {
        struct Request: Encodable {
            let userID: String
            let mediaSourceID: String?
            let deviceProfile = DeviceProfile.directPlayAnything
            let maxStreamingBitrate = DeviceProfile.unlimited
            let enableDirectPlay = true
            let enableDirectStream = true
            let enableTranscoding = false
        }
        struct Response: Decodable {
            let mediaSources: [MediaSource]
            let playSessionID: String?
            let errorCode: String?
        }

        let response: Response = try await transport.post("Items/\(item.id)/PlaybackInfo",
                                                           body: Request(userID: session.user.id, mediaSourceID: mediaSourceID))
        if let error = response.errorCode { throw JellyfinError.notDirectPlayable(reason: error) }
        guard let source = response.mediaSources.first(where: { $0.id == mediaSourceID }) ?? response.mediaSources.first else {
            throw JellyfinError.notDirectPlayable(reason: "no media sources")
        }

        let sidecars = source.streams(.subtitle).compactMap { stream -> SidecarSubtitle? in
            guard stream.isExternal == true, let url = stream.deliveryURL.flatMap(transport.resolve) else { return nil }
            return SidecarSubtitle(streamIndex: stream.index, url: url, name: stream.label, language: stream.language)
        }

        return PlaybackPlan(
            item: item,
            mediaSource: source,
            streamURL: transport.url("Videos/\(item.id)/stream", [
                "static": "true", "mediaSourceId": source.id, "playSessionId": response.playSessionID,
            ]),
            headers: transport.headers,
            playSessionID: response.playSessionID,
            startPosition: startPosition ?? item.userData?.resumePosition,
            sidecarSubtitles: sidecars
        )
    }

    public func report(_ kind: PlaybackProgress.Kind, _ progress: PlaybackProgress) async throws {
        let path = switch kind {
        case .start: "Sessions/Playing"
        case .progress: "Sessions/Playing/Progress"
        case .stop: "Sessions/Playing/Stopped"
        }
        try await transport.send("POST", path, body: progress)
    }
}

/// "Direct play anything": an empty container / codec list matches every file.
struct DeviceProfile: Encodable {
    struct DirectPlay: Encodable { let type = "Video" }
    struct Subtitle: Encodable { let format: String; let method: String }

    static let unlimited = 1_000_000_000
    static let embeddedSubtitles = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "mov_text", "ttml", "sub",
                                    "pgs", "pgssub", "dvdsub", "vobsub", "dvbsub", "dvb_subtitle"]
    static let externalSubtitles = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt"]

    static let directPlayAnything = DeviceProfile()

    let name = "imbue"
    let maxStreamingBitrate = unlimited
    let maxStaticBitrate = unlimited
    let directPlayProfiles = [DirectPlay()]
    let transcodingProfiles: [String] = []
    let subtitleProfiles = embeddedSubtitles.map { Subtitle(format: $0, method: "Embed") }
        + externalSubtitles.map { Subtitle(format: $0, method: "External") }
}
