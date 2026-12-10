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

    /// Jellyfin numbers external streams alongside embedded ones. The container only knows the
    /// embedded ones, in order, so the container index is a stream's position among those.
    public func containerIndex(of jellyfinIndex: Int) -> Int? {
        mediaSource.streams
            .filter { $0.isExternal != true }
            .sorted { $0.index < $1.index }
            .firstIndex { $0.index == jellyfinIndex }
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

    let itemId: String
    let mediaSourceId: String
    let playSessionId: String?
    let positionTicks: Int64
    let isPaused: Bool
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?
    let canSeek = true
    let playMethod = "DirectPlay"

    public init(plan: PlaybackPlan, position: TimeInterval, isPaused: Bool, audioStreamIndex: Int?, subtitleStreamIndex: Int?) {
        itemId = plan.item.id
        mediaSourceId = plan.mediaSource.id
        playSessionId = plan.playSessionID
        positionTicks = Ticks.ticks(max(0, position))
        self.isPaused = isPaused
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }
}

extension JellyfinClient {
    public func playbackPlan(for item: Item, mediaSourceID: String? = nil, startPosition: TimeInterval? = nil) async throws -> PlaybackPlan {
        struct Request: Encodable {
            let userId: String
            let mediaSourceId: String?
            let deviceProfile = DeviceProfile.directPlayAnything
            let maxStreamingBitrate = DeviceProfile.unlimited
            let enableDirectPlay = true
            let enableDirectStream = true
            let enableTranscoding = false
            let autoOpenLiveStream = true
        }
        struct Response: Decodable {
            let mediaSources: [MediaSource]
            let playSessionId: String?
            let errorCode: String?
        }

        let response: Response = try await transport.post("Items/\(item.id)/PlaybackInfo", query: ["userId": session.user.id],
                                                           body: Request(userId: session.user.id, mediaSourceId: mediaSourceID))
        if let error = response.errorCode { throw JellyfinError.notDirectPlayable(reason: error) }
        guard let source = response.mediaSources.first(where: { $0.id == mediaSourceID }) ?? response.mediaSources.first else {
            throw JellyfinError.notDirectPlayable(reason: "no media sources")
        }

        let sidecars = source.streams(.subtitle).compactMap { stream -> SidecarSubtitle? in
            guard stream.isExternal == true, let path = stream.deliveryUrl, let url = absoluteURL(path) else { return nil }
            return SidecarSubtitle(streamIndex: stream.index, url: url, name: stream.label, language: stream.language)
        }

        return PlaybackPlan(
            item: item,
            mediaSource: source,
            streamURL: transport.url("Videos/\(item.id)/stream", [
                "static": "true", "mediaSourceId": source.id, "playSessionId": response.playSessionId,
            ]),
            headers: transport.headers,
            playSessionID: response.playSessionId,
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

    /// Delivery urls are server-relative and may or may not repeat the server's base path.
    func absoluteURL(_ path: String) -> URL? {
        if let absolute = URL(string: path), absolute.scheme != nil { return absolute }
        let base = session.server.path()
        let relative = path.hasPrefix(base) && base != "/" ? String(path.dropFirst(base.count)) : path
        var root = session.server.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        return URL(string: root + (relative.hasPrefix("/") ? relative : "/" + relative))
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
