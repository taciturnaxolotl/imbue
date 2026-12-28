import Foundation

/// A transcode to fragmented MP4 with a single audio track: HEVC video, AAC audio.
public struct FileTranscode: Codable, Sendable, Hashable {
    public var maxWidth: Int
    public var videoBitrate: Int
    public var audioBitrate: Int
    public var audioChannels: Int
    /// A Jellyfin audio stream index, or nil for the server's default.
    public var audioStreamIndex: Int?
    /// A picture subtitle burned into the video.
    public var burnInSubtitle: Int?

    public init(maxWidth: Int, videoBitrate: Int, audioBitrate: Int, audioChannels: Int, audioStreamIndex: Int?, burnInSubtitle: Int?) {
        self.maxWidth = maxWidth
        self.videoBitrate = videoBitrate
        self.audioBitrate = audioBitrate
        self.audioChannels = audioChannels
        self.audioStreamIndex = audioStreamIndex
        self.burnInSubtitle = burnInSubtitle
    }

    public var bitrate: Int { videoBitrate + audioBitrate }
}

extension JellyfinClient {
    /// Sent with every download request.
    public var headers: [String: String] { transport.headers }

    /// The original file, as stored. Only for users whose policy allows content downloading.
    public func downloadURL(_ id: Item.ID) -> URL {
        transport.url("Items/\(id)/Download")
    }

    /// `transcode` as an HLS playlist of fMP4 segments `segmentLength` seconds long. Jellyfin transcodes each
    /// segment when it is asked for, restarting at it after a minute without requests or on a jump ahead.
    public func transcodePlaylistURL(_ id: Item.ID, source: MediaSource.ID, _ transcode: FileTranscode, segmentLength: Int) -> URL {
        // Stream copy would cut segments on the source's keyframes, not on the segment length.
        transport.url("Videos/\(id)/main.m3u8", [
            "mediaSourceId": source, "playSessionId": UUID().uuidString,
            "videoCodec": "hevc", "audioCodec": "aac", "allowVideoStreamCopy": "false", "allowAudioStreamCopy": "false",
            "segmentContainer": "mp4", "segmentLength": String(segmentLength), "minSegments": "1", "breakOnNonKeyFrames": "false",
            "maxWidth": String(transcode.maxWidth), "videoBitRate": String(transcode.videoBitrate),
            "audioBitRate": String(transcode.audioBitrate), "audioChannels": String(transcode.audioChannels),
            "audioStreamIndex": transcode.audioStreamIndex.map(String.init),
            "subtitleStreamIndex": transcode.burnInSubtitle.map(String.init),
            "subtitleMethod": transcode.burnInSubtitle == nil ? nil : "Encode",
        ])
    }

    /// A segment of a transcode playlist, from the uri the playlist gives it, on the server as reached now.
    public func transcodeSegmentURL(_ id: Item.ID, uri: String) -> URL? {
        URL(string: uri, relativeTo: transport.url("Videos/\(id)/main.m3u8"))?.absoluteURL
    }

    /// A text subtitle stream converted to WebVTT by the server.
    public func subtitleURL(_ id: Item.ID, source: MediaSource.ID, stream index: Int) -> URL {
        transport.url("Videos/\(id)/\(source)/Subtitles/\(index)/0/Stream.vtt")
    }

    /// Records what was watched outside a playback session, such as offline. It only ever marks an item played, never
    /// unplayed: a rewatch cut short leaves it watched.
    /// `finishOnly` leaves the server its own position.
    public func save(_ point: ResumePoints.Point, finishOnly: Bool = false) async throws {
        try await transport.send("POST", "UserItems/\(point.itemID)/UserData", query: ["userId": session.user.id], body: SavedProgress(point, finishOnly: finishOnly))
    }

    /// The server's word on an item right now, never from the cache; nil when it has no such item. Asked of the list,
    /// as `Items/{id}` can answer with older user data.
    public func userData(of id: Item.ID) async throws -> UserData? {
        let data = try await transport.send("GET", "Items", query: ["userId": session.user.id, "ids": id], cached: false)
        return try JSON.decoder.decode(Page<Item>.self, from: data).items.first.map { $0.userData ?? UserData() }
    }
}

struct SavedProgress: Encodable {
    let playbackPositionTicks: Int64?
    let played: Bool?
    let lastPlayedDate: String?

    init(_ point: ResumePoints.Point, finishOnly: Bool = false) {
        playbackPositionTicks = finishOnly ? nil : Ticks.ticks(point.position)
        played = point.played || point.owesPlayed ? true : nil
        lastPlayedDate = finishOnly ? nil : point.date.formatted(.iso8601)
    }
}

extension MediaSource {
    /// This source as a `FileTranscode` of it plays: the video at 0, the one kept audio track at 1 as `codec` with
    /// `channels`, then `subtitles` (Jellyfin indices, in order) as external files from 2. Nothing else survives.
    public func transcodedFile(audio: Int?, codec: String, channels: Int, subtitles: [Int]) -> MediaSource {
        var file = self
        let kept = streams(.audio).first { $0.index == audio } ?? audioStream
        let texts = subtitles.compactMap { index in streams.first { $0.index == index } }
        var renumbered = [videoStream, kept].compactMap { $0 } + texts
        for i in renumbered.indices {
            renumbered[i].index = i
            if renumbered[i].type == .subtitle { renumbered[i].isExternal = true }
            if renumbered[i].type == .audio {
                renumbered[i].codec = codec
                renumbered[i].channels = channels
            }
        }
        file.mediaStreams = renumbered
        file.container = "mp4"
        file.transcodingURL = nil
        file.defaultAudioStreamIndex = renumbered.first { $0.type == .audio }?.index
        file.defaultSubtitleStreamIndex = texts.firstIndex { $0.index == defaultSubtitleStreamIndex }.map { renumbered.count - texts.count + $0 }
        return file
    }
}
