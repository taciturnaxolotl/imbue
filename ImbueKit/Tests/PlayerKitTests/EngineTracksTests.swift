import AetherEngine
import Foundation
import Testing
@testable import PlayerKit
@testable import ServerKit

@MainActor
@Suite struct EngineTracksTests {
    static let source = MediaSource(id: "ms", mediaStreams: [
        MediaStream(index: 0, type: .subtitle, codec: "srt", isExternal: true, deliveryMethod: .external),
        MediaStream(index: 1, type: .video, codec: "hevc"),
        MediaStream(index: 2, type: .audio, codec: "eac3"),
        MediaStream(index: 3, type: .subtitle, codec: "pgssub"),
        MediaStream(index: 4, type: .audio, codec: "truehd"),
    ])

    static func plan(_ delivery: PlaybackPlan.Delivery, sidecars: [Int] = [0]) -> PlaybackPlan {
        PlaybackPlan(request: PlaybackRequest(item: Item(id: "1", name: "n", type: .movie)), mediaSource: source,
                     delivery: delivery, streamURL: URL(string: "http://x")!, headers: [:], playSessionID: nil,
                     sidecarSubtitles: sidecars.map { SidecarSubtitle(streamIndex: $0, url: URL(string: "http://x/\($0)")!, name: "s", language: nil) },
                     audioStream: nil, subtitleStream: nil)
    }

    @Test func directPlayMapsToContainerIndices() {
        let plan = Self.plan(.directPlay)
        let streams = Self.source.streams
        #expect(plan.engineTrackID(for: streams[2]) == 1)
        #expect(plan.engineTrackID(for: streams[4]) == 3)
        #expect(plan.engineTrackID(for: streams[3]) == 2)
        #expect(plan.engineTrackID(for: streams[0]) == AetherEngine.externalSubtitleTrackIDBase)
        #expect(plan.engineTrackID(for: streams[1]) == nil)
        #expect(plan.stream(.audio, engineID: 3)?.index == 4)
        #expect(plan.stream(.subtitle, engineID: AetherEngine.externalSubtitleTrackIDBase)?.index == 0)
    }

    @Test func transcodeAudioHasNoEngineID() {
        let plan = Self.plan(.transcode(maxBitrate: 1))
        #expect(plan.engineTrackID(for: Self.source.streams[2]) == nil)
        #expect(plan.stream(.audio, engineID: 400_000) == nil)
        #expect(plan.stream(.audio, engineID: 1) == nil)
        var burned = Self.source.streams[3]
        burned.deliveryMethod = .encode
        #expect(plan.engineTrackID(for: burned) == nil)
    }

    @Test func transcodeEmbeddedSubtitleNeedsRenegotiation() {
        let plan = Self.plan(.transcode(maxBitrate: 1))
        var embedded = Self.source.streams[3]
        #expect(plan.route(of: embedded) == .renegotiate)
        embedded.deliveryMethod = .embed
        #expect(plan.route(of: embedded) == .renegotiate)
        #expect(plan.engineTrackID(for: embedded) == nil)
        #expect(plan.route(of: Self.source.streams[0]) == .sidecar(ordinal: 0))
    }

    @Test func transcodeDroppedSubtitleHasNoRoute() {
        var dropped = Self.source.streams[3]
        dropped.deliveryMethod = .drop
        #expect(Self.plan(.transcode(maxBitrate: 1)).route(of: dropped) == nil)
    }

    @Test func directPlayEncodedSubtitleHasNoRoute() {
        var encoded = Self.source.streams[3]
        encoded.deliveryMethod = .encode
        #expect(Self.plan(.directPlay).route(of: encoded) == nil)
    }

    @Test func planSubtitlesAreTheRoutedOnes() {
        #expect(Self.plan(.directPlay).subtitles.map(\.index) == [0, 3])
        #expect(Self.plan(.directPlay, sidecars: []).subtitles.map(\.index) == [3], "an external without a url")
        #expect(Self.plan(.transcode(maxBitrate: 1), sidecars: []).subtitles.map(\.index) == [0, 3])
    }

    @Test func undeliveredSubtitleHasNoRoute() {
        let plan = Self.plan(.directPlay)
        for method in [MediaStream.Delivery.drop, .hls, .other] {
            var stream = Self.source.streams[3]
            stream.deliveryMethod = method
            #expect(plan.route(of: stream) == nil)
        }
        var embedded = Self.source.streams[3]
        embedded.deliveryMethod = .embed
        #expect(plan.route(of: embedded) == .embedded(containerIndex: 2))
    }
}
