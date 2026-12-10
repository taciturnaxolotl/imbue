import Foundation

public struct SidecarSubtitle: Sendable, Hashable {
    /// Jellyfin's stream index, used when reporting the selection back.
    public let streamIndex: Int
    public let url: URL
    public let name: String
    public let language: String?
}

/// How much of the original the client asks for. Anything below the file's bitrate makes Jellyfin transcode.
public enum StreamingQuality: Codable, Sendable, Hashable {
    /// The original when the link measurably carries it, otherwise a transcode sized to the link.
    case auto
    case original
    case capped(megabits: Int)

    /// A link must carry this much more than the file's average to direct play it; bitrate peaks run well above the average.
    static let headroom = 1.3
    /// The share of a measured link a transcode may use.
    static let linkShare = 0.7
}

/// Everything the player needs to play one item, and to report on it.
public struct PlaybackPlan: Sendable {
    public enum Method: String, Sendable { case directPlay = "DirectPlay", transcode = "Transcode" }

    public let item: Item
    public let mediaSource: MediaSource
    public let method: Method
    public let streamURL: URL
    /// Sent by the engine on every request. Direct play urls carry no token; Jellyfin's HLS
    /// transcode urls keep the one it puts in every segment url anyway.
    public let headers: [String: String]
    public let playSessionID: String?
    public let startPosition: TimeInterval?
    public let sidecarSubtitles: [SidecarSubtitle]
    /// The cap a transcode was negotiated under, so a track change can renegotiate with the same one.
    public let maxBitrate: Int?
    public let audioStreamIndex: Int?
    public let subtitleStreamIndex: Int?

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
        return audio.first { $0.index == (audioStreamIndex ?? mediaSource.defaultAudioStreamIndex) } ?? audio.first
    }

    public var defaultSubtitleStream: MediaStream? {
        (subtitleStreamIndex ?? mediaSource.defaultSubtitleStreamIndex).flatMap { index in mediaSource.streams.first { $0.index == index } }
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
    let playMethod: String

    public init(plan: PlaybackPlan, position: TimeInterval, isPaused: Bool, audioStreamIndex: Int?, subtitleStreamIndex: Int?) {
        itemID = plan.item.id
        mediaSourceID = plan.mediaSource.id
        playSessionID = plan.playSessionID
        positionTicks = Ticks.ticks(max(0, position))
        playMethod = plan.method.rawValue
        self.isPaused = isPaused
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }
}

extension JellyfinClient {
    /// Negotiates playback at the requested quality. `.auto` measures the link while it asks for the
    /// original, and renegotiates a transcode only when the link can't carry the file.
    public func playbackPlan(for item: Item, quality: StreamingQuality = .original, mediaSourceID: String? = nil,
                             startPosition: TimeInterval? = nil, audioStreamIndex: Int? = nil,
                             subtitleStreamIndex: Int? = nil) async throws -> PlaybackPlan {
        let negotiate = { (cap: Int?) in
            try await playbackPlan(for: item, maxBitrate: cap, mediaSourceID: mediaSourceID, startPosition: startPosition,
                                   audioStreamIndex: audioStreamIndex, subtitleStreamIndex: subtitleStreamIndex)
        }
        // A transcode burns picture subtitles in, which slows its start; only do it when the viewer picked one.
        let transcode = { (cap: Int, original: PlaybackPlan) in
            let burnsDefault = subtitleStreamIndex == nil && original.defaultSubtitleStream.map(DeviceProfile.isBitmap) == true
            return try await playbackPlan(for: item, maxBitrate: cap, mediaSourceID: mediaSourceID, startPosition: startPosition,
                                          audioStreamIndex: audioStreamIndex, subtitleStreamIndex: burnsDefault ? -1 : subtitleStreamIndex)
        }
        switch quality {
        case .original:
            return try await negotiate(nil)
        case .capped(let megabits):
            let original = try await negotiate(nil)
            guard let bitrate = original.mediaSource.bitrate, bitrate > megabits * 1_000_000 else { return original }
            return try await transcode(megabits * 1_000_000, original)
        case .auto:
            async let link = try? measureBandwidth()
            let original = try await negotiate(nil)
            guard let link = await link, let bitrate = original.mediaSource.bitrate,
                  link < Double(bitrate) * StreamingQuality.headroom else { return original }
            return try await transcode(Int(link * StreamingQuality.linkShare), original)
        }
    }

    func playbackPlan(for item: Item, maxBitrate: Int?, mediaSourceID: String?, startPosition: TimeInterval?,
                      audioStreamIndex: Int?, subtitleStreamIndex: Int?) async throws -> PlaybackPlan {
        struct Request: Encodable {
            let userID: String
            let mediaSourceID: String?
            let deviceProfile: DeviceProfile
            let maxStreamingBitrate: Int
            let audioStreamIndex: Int?
            let subtitleStreamIndex: Int?
            let enableDirectPlay = true
            let enableDirectStream = true
            let enableTranscoding: Bool
        }
        struct Response: Decodable {
            let mediaSources: [MediaSource]
            let playSessionID: String?
            let errorCode: String?
        }

        let profile = DeviceProfile(maxBitrate: maxBitrate)
        let response: Response = try await transport.post("Items/\(item.id)/PlaybackInfo", body: Request(
            userID: session.user.id, mediaSourceID: mediaSourceID, deviceProfile: profile,
            maxStreamingBitrate: profile.maxStreamingBitrate, audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex, enableTranscoding: maxBitrate != nil))
        if let error = response.errorCode { throw JellyfinError.notDirectPlayable(reason: error) }
        guard let source = response.mediaSources.first(where: { $0.id == mediaSourceID }) ?? response.mediaSources.first else {
            throw JellyfinError.notDirectPlayable(reason: "no media sources")
        }

        // Externals, and on a transcode the embedded text tracks Jellyfin extracts, arrive by url.
        let sidecars = source.streams(.subtitle).compactMap { stream -> SidecarSubtitle? in
            guard stream.deliveryMethod == "External", let url = stream.deliveryURL.flatMap(transport.resolve) else { return nil }
            return SidecarSubtitle(streamIndex: stream.index, url: url, name: stream.label, language: stream.language)
        }

        let transcodeURL = maxBitrate == nil ? nil : source.transcodingURL.flatMap(transport.absolute)
        return PlaybackPlan(
            item: item,
            mediaSource: source,
            method: transcodeURL == nil ? .directPlay : .transcode,
            streamURL: transcodeURL ?? transport.url("Videos/\(item.id)/stream", [
                "static": "true", "mediaSourceId": source.id, "playSessionId": response.playSessionID,
            ]),
            headers: transport.headers,
            playSessionID: response.playSessionID,
            startPosition: startPosition ?? item.userData?.resumePosition,
            sidecarSubtitles: sidecars,
            maxBitrate: transcodeURL == nil ? nil : maxBitrate,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex
        )
    }

    /// Bits per second from this client to the server, timed over Jellyfin's bitrate test payload.
    /// A small probe answers for slow links; a fast one gets a larger, latency-proof second probe.
    public func measureBandwidth() async throws -> Double {
        func probe(_ bytes: Int) async throws -> Double {
            let start = ContinuousClock.now
            let data = try await transport.send("GET", "Playback/BitrateTest", query: ["size": String(bytes)])
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            return Double(data.count * 8) / max(seconds, 0.001)
        }
        let rough = try await probe(256_000)
        guard rough > 20_000_000 else { return rough }
        return try await probe(min(20_000_000, Int(rough / 8 / 2)))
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

/// Direct play anything (an empty container / codec list matches every file), plus an HLS
/// transcode Jellyfin falls back to when the file is over `maxBitrate`.
struct DeviceProfile: Encodable {
    struct DirectPlay: Encodable { let type = "Video" }
    struct Subtitle: Encodable { let format: String; let method: String }
    struct Transcoding: Encodable {
        let type = "Video"
        // MPEG-TS segments: AVPlayer gives an fMP4 init segment only 3 s, less than a cold server transcode needs.
        let container = "ts"
        let `protocol` = "hls"
        let context = "Streaming"
        let videoCodec = "hevc,h264"
        let audioCodec = "eac3,ac3,aac"
        let maxAudioChannels = "6"
        let breakOnNonKeyFrames = true
        let minSegments = 1
    }

    static let unlimited = 1_000_000_000
    static let embeddedSubtitles = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt", "mov_text", "ttml", "sub",
                                    "pgs", "pgssub", "dvdsub", "vobsub", "dvbsub", "dvb_subtitle"]
    static let textSubtitles = ["srt", "subrip", "ass", "ssa", "vtt", "webvtt"]
    static let bitmapSubtitles = ["pgs", "pgssub", "dvdsub", "vobsub", "dvbsub", "dvb_subtitle"]

    static func isBitmap(_ stream: MediaStream) -> Bool {
        stream.isExternal != true && bitmapSubtitles.contains(stream.codec?.lowercased() ?? "")
    }

    let name = "imbue"
    let maxStreamingBitrate: Int
    let maxStaticBitrate: Int
    let directPlayProfiles = [DirectPlay()]
    let transcodingProfiles: [Transcoding]
    let subtitleProfiles: [Subtitle]

    init(maxBitrate: Int?) {
        maxStreamingBitrate = maxBitrate ?? Self.unlimited
        maxStaticBitrate = maxBitrate ?? Self.unlimited
        transcodingProfiles = maxBitrate == nil ? [] : [Transcoding()]
        // A transcode can't carry embedded subtitles: text goes out as files, pictures are burned in.
        subtitleProfiles = maxBitrate == nil
            ? Self.embeddedSubtitles.map { Subtitle(format: $0, method: "Embed") } + Self.textSubtitles.map { Subtitle(format: $0, method: "External") }
            : Self.textSubtitles.map { Subtitle(format: $0, method: "External") } + Self.bitmapSubtitles.map { Subtitle(format: $0, method: "Encode") }
    }
}
