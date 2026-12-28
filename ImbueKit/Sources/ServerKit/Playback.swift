import Foundation

public struct SidecarSubtitle: Sendable, Hashable {
    /// Jellyfin's stream index, used when reporting the selection back.
    public let streamIndex: Int
    public let url: URL
    public let name: String
    public let language: String?

    public init(streamIndex: Int, url: URL, name: String, language: String?) {
        self.streamIndex = streamIndex
        self.url = url
        self.name = name
        self.language = language
    }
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

    /// The bits per second to transcode under, or nil when the original fits. `link` is the measured
    /// link in bits per second, which only `auto` reads.
    func transcodeCap(bitrate: Int?, link: Double?) -> Int? {
        let cap: Int? = switch self {
        case .original: nil
        case .capped(let megabits): megabits * 1_000_000
        case .auto: link.map { Int($0 * Self.linkShare) }
        }
        guard let cap, let bitrate, Double(bitrate) * Self.headroom > Double(cap) else { return nil }
        return cap
    }
}

public enum SubtitleChoice: Sendable, Hashable {
    /// Whatever the server picks from the user's profile.
    case serverDefault
    case off
    /// This Jellyfin stream index.
    case stream(Int)

    /// What PlaybackInfo takes: nil for the default, -1 for off.
    var wireIndex: Int? {
        switch self {
        case .serverDefault: nil
        case .off: -1
        case .stream(let index): index
        }
    }
}

/// What the viewer asked to play.
public struct PlaybackRequest: Sendable {
    public var item: Item
    public var mediaSourceID: String?
    /// Overrides the server's resume point; 0 starts over.
    public var startPosition: TimeInterval?
    /// A Jellyfin audio stream index, or nil for the server's default.
    public var audio: Int?
    public var subtitle: SubtitleChoice

    public init(item: Item, mediaSourceID: String? = nil, startPosition: TimeInterval? = nil, audio: Int? = nil,
                subtitle: SubtitleChoice = .serverDefault) {
        self.item = item
        self.mediaSourceID = mediaSourceID
        self.startPosition = startPosition
        self.audio = audio
        self.subtitle = subtitle
    }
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
        /// Only a new transcode changes it: burned into the video, or left out of this one.
        case renegotiate
    }

    public let request: PlaybackRequest
    public let mediaSource: MediaSource
    public let delivery: Delivery
    public let streamURL: URL
    /// Sent by the engine on every request. Direct play urls carry no token; Jellyfin's HLS
    /// transcode urls keep the one it puts in every segment url anyway.
    public let headers: [String: String]
    public let playSessionID: String?
    public let sidecarSubtitles: [SidecarSubtitle]
    /// The tracks this plan was negotiated with: the viewer's pick, else the server's default.
    public let audioStream: MediaStream?
    public let subtitleStream: MediaStream?
    /// The item's skippable segments, fetched once with the first plan and carried through renegotiations.
    public internal(set) var segments: [MediaSegment] = []

    public var item: Item { request.item }
    public var startPosition: TimeInterval? { request.startPosition ?? item.userData?.resumePosition }

    /// The ffmpeg stream index for a Jellyfin stream index. Jellyfin numbers external subtitles in the
    /// same sequence (first on current servers) and can leave gaps where a library hides embedded
    /// subtitles, so only the externals numbered below a stream shift it.
    public func containerIndex(of jellyfinIndex: Int) -> Int? {
        let streams = mediaSource.streams
        guard let stream = streams.first(where: { $0.index == jellyfinIndex }), stream.isExternal != true else { return nil }
        return jellyfinIndex - streams.count { $0.isExternal == true && $0.index < jellyfinIndex }
    }

    /// Nil for a subtitle the viewer can't get from this plan: dropped, or not delivered in a direct play.
    public func route(of subtitle: MediaStream) -> SubtitleRoute? {
        if let ordinal = sidecarSubtitles.firstIndex(where: { $0.streamIndex == subtitle.index }) { return .sidecar(ordinal: ordinal) }
        switch (delivery, subtitle.deliveryMethod) {
        case (.directPlay, .embed), (.directPlay, nil): return containerIndex(of: subtitle.index).map { .embedded(containerIndex: $0) }
        case (.directPlay, _), (.transcode, .drop): return nil
        case (.transcode, _): return .renegotiate
        }
    }

    /// The subtitle streams the viewer can pick in this plan.
    public var subtitles: [MediaStream] { mediaSource.streams(.subtitle).filter { route(of: $0) != nil } }

    public func segment(at time: TimeInterval) -> MediaSegment? { segments.first { $0.contains(time) } }

    /// A transcode url with subtitles forced off. PlaybackInfo ignores -1 and falls back to the default
    /// subtitle; the stream url is what ffmpeg obeys.
    static func subtitlesOff(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.percentEncodedQueryItems = parts.percentEncodedQueryItems?
            .filter { $0.name != "SubtitleMethod" }
            .map { $0.name == "SubtitleStreamIndex" ? URLQueryItem(name: $0.name, value: "-1") : $0 }
        return parts.url ?? url
    }
}

extension PlaybackPlan {
    /// A file on disk, such as a download, played as is: its default tracks, subtitles from local files, no server session.
    public init(local file: URL, item: Item, mediaSource: MediaSource, sidecarSubtitles: [SidecarSubtitle],
                startPosition: TimeInterval?, segments: [MediaSegment]) {
        let audio = mediaSource.audioStream
        self.init(request: PlaybackRequest(item: item, mediaSourceID: mediaSource.id, startPosition: startPosition, audio: audio?.index),
                  mediaSource: mediaSource, delivery: .directPlay, streamURL: file, headers: [:], playSessionID: nil,
                  sidecarSubtitles: sidecarSubtitles, audioStream: audio,
                  subtitleStream: mediaSource.streams(.subtitle).first { $0.index == mediaSource.defaultSubtitleStreamIndex },
                  segments: segments)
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
    /// as a transcode. Segments are best effort: none on a server without a segment provider or a failed fetch.
    public func playbackPlan(_ request: PlaybackRequest, quality: StreamingQuality) async throws -> PlaybackPlan {
        async let link = quality == .auto ? try? Bandwidth.measure(self) : nil
        async let segments = (try? mediaSegments(for: request.item.id)) ?? []
        var plan = try await negotiate(request, delivery: .directPlay)
        if let cap = quality.transcodeCap(bitrate: plan.mediaSource.bitrate, link: await link) {
            // Burning in picture subtitles slows a transcode's start, so only a picture subtitle the viewer picked is kept.
            var request = request
            if request.subtitle == .serverDefault, plan.subtitleStream?.isBitmapSubtitle == true { request.subtitle = .off }
            plan = try await negotiate(request, delivery: .transcode(maxBitrate: cap))
        }
        plan.segments = await segments
        return plan
    }

    /// The same item, source and delivery with other tracks, picking up at `position`.
    public func renegotiate(_ plan: PlaybackPlan, at position: TimeInterval, audio: Int?, subtitle: SubtitleChoice) async throws -> PlaybackPlan {
        var request = plan.request
        request.mediaSourceID = plan.mediaSource.id
        request.startPosition = position
        request.audio = audio
        request.subtitle = subtitle
        var next = try await negotiate(request, delivery: plan.delivery)
        next.segments = plan.segments
        return next
    }

    private func negotiate(_ request: PlaybackRequest, delivery: PlaybackPlan.Delivery) async throws -> PlaybackPlan {
        struct Response: Decodable {
            let mediaSources: [MediaSource]
            let playSessionID: String?
            let errorCode: String?
        }

        let response: Response = try await transport.post("Items/\(request.item.id)/PlaybackInfo",
                                                          body: PlaybackInfoBody(request, delivery: delivery, userID: session.user.id))
        if let error = response.errorCode { throw JellyfinError.playbackRefused(reason: error) }
        guard let source = response.mediaSources.first(where: { $0.id == request.mediaSourceID }) ?? response.mediaSources.first else {
            throw JellyfinError.playbackRefused(reason: "no media sources")
        }

        // Externals, and on a transcode the embedded text tracks Jellyfin extracts, arrive by url.
        let sidecars = source.streams(.subtitle).compactMap { stream -> SidecarSubtitle? in
            guard stream.deliveryMethod == .external, let url = stream.deliveryURL.flatMap({ transport.absolute($0, keepingToken: false) }) else { return nil }
            return SidecarSubtitle(streamIndex: stream.index, url: url, name: stream.label, language: stream.language)
        }
        let streamURL: URL
        switch delivery {
        case .directPlay:
            streamURL = transport.url("Videos/\(request.item.id)/stream", [
                "static": "true", "mediaSourceId": source.id, "playSessionId": response.playSessionID,
            ])
        case .transcode:
            guard let url = source.transcodingURL.flatMap({ transport.absolute($0, keepingToken: true) }) else {
                throw JellyfinError.playbackRefused(reason: "no transcode")
            }
            streamURL = request.subtitle == .off ? PlaybackPlan.subtitlesOff(url) : url
        }
        let audio = source.streams(.audio)
        let subtitleIndex = request.subtitle.wireIndex ?? source.defaultSubtitleStreamIndex

        return PlaybackPlan(
            request: request,
            mediaSource: source,
            delivery: delivery,
            streamURL: streamURL,
            headers: transport.headers,
            playSessionID: response.playSessionID,
            sidecarSubtitles: sidecars,
            audioStream: audio.first { $0.index == (request.audio ?? source.defaultAudioStreamIndex) } ?? audio.first,
            subtitleStream: request.subtitle == .off ? nil : source.streams(.subtitle).first { $0.index == subtitleIndex }
        )
    }

    /// Bits per second from this client to the server, timed over Jellyfin's bitrate test payload.
    /// A small probe answers for slow links; a fast one gets a larger, latency-proof second probe.
    func measureBandwidth() async throws -> Double {
        func probe(_ bytes: Int) async throws -> Double {
            let start = ContinuousClock.now
            let data = try await transport.send("GET", "Playback/BitrateTest", query: ["size": String(bytes)], cached: false)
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

    /// Keeps a paused transcode going, which the server otherwise ends within a minute, without reporting a position.
    public func keepTranscode(_ playSessionID: String) async throws {
        try await transport.send("POST", "Sessions/Playing/Ping", query: ["playSessionId": playSessionID])
    }
}

/// A PlaybackInfo ask for exactly one delivery, so the server never swaps a transcode for a direct play or back.
struct PlaybackInfoBody: Encodable {
    let userID: String
    let mediaSourceID: String?
    let deviceProfile: DeviceProfile
    let maxStreamingBitrate: Int
    let audioStreamIndex: Int?
    let subtitleStreamIndex: Int?
    let enableDirectPlay: Bool
    let enableDirectStream: Bool
    let enableTranscoding: Bool

    init(_ request: PlaybackRequest, delivery: PlaybackPlan.Delivery, userID: String) {
        let direct = delivery == .directPlay
        self.userID = userID
        mediaSourceID = request.mediaSourceID
        deviceProfile = DeviceProfile(delivery)
        maxStreamingBitrate = deviceProfile.maxStreamingBitrate
        audioStreamIndex = request.audio
        subtitleStreamIndex = request.subtitle.wireIndex
        enableDirectPlay = direct
        enableDirectStream = direct
        enableTranscoding = !direct
    }
}

/// Direct play anything (an empty container / codec list matches every file), or an HLS
/// transcode under `maxBitrate`.
struct DeviceProfile: Encodable {
    struct DirectPlay: Encodable { let type = "Video" }
    struct Subtitle: Encodable { let format: String; let method: MediaStream.Delivery }
    struct Transcoding: Encodable {
        let type = "Video"
        // fMP4, since AVPlayer won't play HEVC from MPEG-TS segments. Its 3 s wait for the init segment
        // needs the server's CUDA cache warm; see the prattle config.
        let container = "mp4"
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
    let transcodingProfiles: [Transcoding]
    let subtitleProfiles: [Subtitle]
}

extension DeviceProfile {
    /// A transcode can't carry embedded subtitles: text goes out as files, pictures are burned in.
    init(_ delivery: PlaybackPlan.Delivery) {
        func subtitles(_ formats: [String], _ method: MediaStream.Delivery) -> [Subtitle] {
            formats.map { Subtitle(format: $0, method: method) }
        }
        switch delivery {
        case .directPlay:
            self.init(maxStreamingBitrate: Self.unlimited, maxStaticBitrate: Self.unlimited, transcodingProfiles: [],
                      subtitleProfiles: subtitles(Self.embeddedSubtitles, .embed) + subtitles(Self.textSubtitles, .external))
        case .transcode(let cap):
            self.init(maxStreamingBitrate: cap, maxStaticBitrate: cap, transcodingProfiles: [Transcoding()],
                      subtitleProfiles: subtitles(Self.textSubtitles, .external) + subtitles(Self.bitmapSubtitles, .encode))
        }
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
