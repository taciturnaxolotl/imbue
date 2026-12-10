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
    public enum Delivery: Sendable, Equatable {
        case directPlay
        /// A server transcode, negotiated under this cap in bits per second.
        case transcode(maxBitrate: Int)

        var playMethod: String { self == .directPlay ? "DirectPlay" : "Transcode" }
    }

    /// Where a subtitle stream reaches the player, as the server decided it.
    public enum SubtitleRoute: Sendable, Equatable {
        /// In the container, at this ffmpeg stream index.
        case embedded(containerIndex: Int)
        /// A separate file: the plan's `sidecarSubtitles[ordinal]`.
        case sidecar(ordinal: Int)
        /// Drawn into the video by the server; changing it means a new transcode.
        case burnedIn
    }

    public let item: Item
    public let mediaSource: MediaSource
    public let delivery: Delivery
    public let streamURL: URL
    /// Sent by the engine on every request. Direct play urls carry no token; Jellyfin's HLS
    /// transcode urls keep the one it puts in every segment url anyway.
    public let headers: [String: String]
    public let playSessionID: String?
    public let startPosition: TimeInterval?
    public let sidecarSubtitles: [SidecarSubtitle]
    /// The tracks this plan was negotiated with: the viewer's pick, else the server's default.
    public let audioStream: MediaStream?
    public let subtitleStream: MediaStream?

    /// The ffmpeg stream index for a Jellyfin stream index. Jellyfin numbers external subtitles in the
    /// same sequence (first on current servers) and can leave gaps where a library hides embedded
    /// subtitles, so only the externals numbered below a stream shift it.
    public func containerIndex(of jellyfinIndex: Int) -> Int? {
        let streams = mediaSource.streams
        guard let stream = streams.first(where: { $0.index == jellyfinIndex }), stream.isExternal != true else { return nil }
        return jellyfinIndex - streams.count { $0.isExternal == true && $0.index < jellyfinIndex }
    }

    public func route(of subtitle: MediaStream) -> SubtitleRoute? {
        if let ordinal = sidecarSubtitles.firstIndex(where: { $0.streamIndex == subtitle.index }) { return .sidecar(ordinal: ordinal) }
        if subtitle.deliveryMethod == "Encode" { return .burnedIn }
        return containerIndex(of: subtitle.index).map { .embedded(containerIndex: $0) }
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
        playMethod = plan.delivery.playMethod
        self.isPaused = isPaused
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }
}

extension JellyfinClient {
    /// Negotiates playback at the requested quality. The first ask is always for the original, which
    /// also tells us its bitrate; only a file the cap or the measured link can't carry is asked for again
    /// as a transcode. `subtitleStreamIndex` -1 turns subtitles off.
    public func playbackPlan(for item: Item, quality: StreamingQuality = .original, mediaSourceID: String? = nil,
                             startPosition: TimeInterval? = nil, audioStreamIndex: Int? = nil,
                             subtitleStreamIndex: Int? = nil) async throws -> PlaybackPlan {
        async let link = quality == .auto ? try? Bandwidth.measure(self) : nil
        let original = try await playbackPlan(for: item, delivery: .directPlay, mediaSourceID: mediaSourceID, startPosition: startPosition,
                                              audioStreamIndex: audioStreamIndex, subtitleStreamIndex: subtitleStreamIndex)
        let cap: Int? = switch quality {
        case .original: nil
        case .capped(let megabits): megabits * 1_000_000
        case .auto: await link.map { Int($0 * StreamingQuality.linkShare) }
        }
        guard let cap, let bitrate = original.mediaSource.bitrate, Double(bitrate) * StreamingQuality.headroom > Double(cap) else {
            return original
        }
        // Burning in picture subtitles slows a transcode's start, so only a picture subtitle the viewer picked is kept.
        let burnsDefault = subtitleStreamIndex == nil && original.subtitleStream?.isBitmapSubtitle == true
        return try await playbackPlan(for: item, delivery: .transcode(maxBitrate: cap), mediaSourceID: mediaSourceID,
                                      startPosition: startPosition, audioStreamIndex: audioStreamIndex,
                                      subtitleStreamIndex: burnsDefault ? -1 : subtitleStreamIndex)
    }

    public func playbackPlan(for item: Item, delivery: PlaybackPlan.Delivery, mediaSourceID: String?, startPosition: TimeInterval?,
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

        let profile = DeviceProfile.for(delivery)
        let response: Response = try await transport.post("Items/\(item.id)/PlaybackInfo", body: Request(
            userID: session.user.id, mediaSourceID: mediaSourceID, deviceProfile: profile,
            maxStreamingBitrate: profile.maxStreamingBitrate, audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex, enableTranscoding: delivery != .directPlay))
        if let error = response.errorCode { throw JellyfinError.notDirectPlayable(reason: error) }
        guard let source = response.mediaSources.first(where: { $0.id == mediaSourceID }) ?? response.mediaSources.first else {
            throw JellyfinError.notDirectPlayable(reason: "no media sources")
        }

        // Externals, and on a transcode the embedded text tracks Jellyfin extracts, arrive by url.
        let sidecars = source.streams(.subtitle).compactMap { stream -> SidecarSubtitle? in
            guard stream.deliveryMethod == "External", let url = stream.deliveryURL.flatMap(transport.resolve) else { return nil }
            return SidecarSubtitle(streamIndex: stream.index, url: url, name: stream.label, language: stream.language)
        }
        var transcodeURL = delivery == .directPlay ? nil : source.transcodingURL.flatMap(transport.absolute)
        // PlaybackInfo ignores -1 and falls back to the default subtitle; the stream url is what ffmpeg obeys.
        if subtitleStreamIndex == -1, let url = transcodeURL, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = parts.queryItems?
                .filter { $0.name != "SubtitleMethod" }
                .map { $0.name == "SubtitleStreamIndex" ? URLQueryItem(name: $0.name, value: "-1") : $0 }
            transcodeURL = parts.url
        }
        let audio = source.streams(.audio)
        let subtitleIndex = subtitleStreamIndex ?? source.defaultSubtitleStreamIndex

        return PlaybackPlan(
            item: item,
            mediaSource: source,
            delivery: transcodeURL == nil ? .directPlay : delivery,
            streamURL: transcodeURL ?? transport.url("Videos/\(item.id)/stream", [
                "static": "true", "mediaSourceId": source.id, "playSessionId": response.playSessionID,
            ]),
            headers: transport.headers,
            playSessionID: response.playSessionID,
            startPosition: startPosition ?? item.userData?.resumePosition,
            sidecarSubtitles: sidecars,
            audioStream: audio.first { $0.index == (audioStreamIndex ?? source.defaultAudioStreamIndex) } ?? audio.first,
            subtitleStream: subtitleStreamIndex == -1 ? nil : source.streams(.subtitle).first { $0.index == subtitleIndex }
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
        return try await probe(4_000_000)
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
    struct Codec: Encodable {
        struct Condition: Encodable {
            let condition = "EqualsAny"
            let property = "VideoRangeType"
            let value: String
            let isRequired = false
        }
        let type = "Video"
        let codec = "hevc"
        let conditions: [Condition]
    }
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


    let name = "imbue"
    let maxStreamingBitrate: Int
    let maxStaticBitrate: Int
    let directPlayProfiles = [DirectPlay()]
    /// HDR survives an HEVC transcode instead of being tone mapped to SDR; AVPlayer maps it for SDR screens.
    let codecProfiles = [Codec(conditions: [.init(value: "SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHLG|DOVIWithSDR|DOVIWithHDR10Plus|DOVIWithEL|DOVIWithELHDR10Plus|DOVIInvalid")])]
    let transcodingProfiles: [Transcoding]
    let subtitleProfiles: [Subtitle]

    static func `for`(_ delivery: PlaybackPlan.Delivery) -> DeviceProfile {
        switch delivery {
        case .directPlay: directPlay
        case .transcode(let cap): transcode(cap: cap)
        }
    }

    static let directPlay = DeviceProfile(
        maxStreamingBitrate: unlimited, maxStaticBitrate: unlimited, transcodingProfiles: [],
        subtitleProfiles: embeddedSubtitles.map { Subtitle(format: $0, method: "Embed") } + textSubtitles.map { Subtitle(format: $0, method: "External") })

    /// A transcode can't carry embedded subtitles: text goes out as files, pictures are burned in.
    static func transcode(cap: Int) -> DeviceProfile {
        DeviceProfile(
            maxStreamingBitrate: cap, maxStaticBitrate: cap, transcodingProfiles: [Transcoding()],
            subtitleProfiles: textSubtitles.map { Subtitle(format: $0, method: "External") } + bitmapSubtitles.map { Subtitle(format: $0, method: "Encode") })
    }
}

/// The last link measurement per server, reused for a few minutes so back-to-back plays start without probing.
enum Bandwidth {
    private static let cache = Cache()
    static let lifetime: Duration = .seconds(300)

    static func measure(_ client: JellyfinClient) async throws -> Double {
        let server = client.session.server
        if let cached = await cache.value(for: server) { return cached }
        let measured = try await client.measureBandwidth()
        await cache.store(measured, for: server)
        return measured
    }

    private actor Cache {
        private var entries: [URL: (bitsPerSecond: Double, at: ContinuousClock.Instant)] = [:]

        func value(for server: URL) -> Double? {
            entries[server].flatMap { ContinuousClock.now - $0.at < Bandwidth.lifetime ? $0.bitsPerSecond : nil }
        }

        func store(_ value: Double, for server: URL) {
            entries[server] = (value, .now)
        }
    }
}
