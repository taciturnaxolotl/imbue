import Foundation
import Testing
@testable import ServerKit

@Suite struct DisplayTests {
    @Test(arguments: [
        (4689.0, true, "01:18:09"), (4689, false, "1:18:09"), (69, false, "1:09"), (69, true, "00:01:09"),
        (-5, true, "00:00:00"), (.nan, true, "--:--"), (.infinity, false, "--:--"),
    ])
    func clock(seconds: TimeInterval, padsHours: Bool, expected: String) {
        #expect(formatClock(seconds, padsHours: padsHours) == expected)
    }

    @Test(arguments: [
        (60.0, "1 min"), (61, "1 min"), (119, "2 min"), (3570, "1 hr"), (3600, "1 hr"), (3660, "1 hr 1 min"), (7140, "1 hr 59 min"),
    ])
    func runtime(seconds: TimeInterval, expected: String) {
        #expect(formatRuntime(seconds) == expected)
    }

    @Test(arguments: [
        ("stereo", nil, "2.0"), ("mono", nil, "1.0"), ("5.1(side)", nil, "5.1"), ("7.1", 8, "7.1"),
        ("quad", 4, "3.1"), (nil, 6, "5.1"), (nil, 2, "2.0"), (nil, 1, "1.0"), (nil, 0, nil), (nil, nil, nil),
    ] as [(String?, Int?, String?)])
    func channels(layout: String?, channels: Int?, expected: String?) {
        #expect(MediaStream(index: 0, type: .audio, channels: channels, channelLayout: layout).channelLabel == expected)
    }

    @Test(arguments: [
        (3840, 2160, "4K"), (3840, 1600, "4K"), (1920, 1080, "HD"), (1280, 536, "HD"), (960, 700, "HD"),
        (720, 480, nil), (nil, nil, nil),
    ] as [(Int?, Int?, String?)])
    func resolution(width: Int?, height: Int?, expected: String?) {
        #expect(Self.source(video: MediaStream(index: 0, type: .video, width: width, height: height)).resolutionLabel == expected)
    }

    @Test(arguments: [
        ("DOVIWithHDR10", "Dolby Vision"), ("DOVIWithHLG", "Dolby Vision"), ("HDR10Plus", "HDR10+"), ("HDR10", "HDR"),
        ("HLG", "HLG"), ("SDR", nil), (nil, nil),
    ] as [(String?, String?)])
    func dynamicRange(range: String?, expected: String?) {
        #expect(Self.source(video: MediaStream(index: 0, type: .video, videoRangeType: range)).dynamicRangeLabel == expected)
    }

    @Test func immersiveAudioAndBadges() {
        let atmos = MediaStream(index: 1, type: .audio, audioSpatialFormat: "DolbyAtmos")
        let dtsx = MediaStream(index: 1, type: .audio, displayTitle: "DTS:X 7.1")
        let video = MediaStream(index: 0, type: .video, height: 2160, videoRangeType: "DOVI")
        #expect(Self.source(video: video, audio: [atmos]).qualityBadges == ["4K", "Dolby Vision", "Atmos"])
        #expect(Self.source(video: video, audio: [dtsx]).immersiveAudioLabel == "DTS:X")
        #expect(Self.source(video: video).immersiveAudioLabel == nil)
    }

    @Test func audioStreamPrefersTheDefault() {
        let audio = [MediaStream(index: 1, type: .audio, codec: "eac3"), MediaStream(index: 2, type: .audio, codec: "truehd")]
        var source = Self.source(video: nil, audio: audio)
        #expect(source.audioStream?.index == 1)
        source.defaultAudioStreamIndex = 2
        #expect(source.audioStream?.index == 2)
        source.defaultAudioStreamIndex = 9
        #expect(source.audioStream?.index == 1)
    }

    @Test func namesTheTrueHDTrack() throws {
        let json = #"{ "Id": "ms", "MediaStreams": [{ "Index": 0, "Type": "Video", "Codec": "h264" },"#
            + #"{ "Index": 1, "Type": "Audio", "Codec": "truehd", "ChannelLayout": "7.1" }] }"#
        let source = try JSON.decoder.decode(MediaSource.self, from: Data(json.utf8))
        #expect(source.videoStream?.codecName == "H.264")
        #expect(source.audioStream?.codecName == "TrueHD")
        #expect(source.audioStream?.channelLabel == "7.1")
        #expect(MediaStream(index: 0, type: .audio, codec: "mp3").codecName == "MP3")
    }

    @Test func byline() {
        var episode = Item(id: "e", name: "Pilot", type: .episode)
        episode.seriesName = "Show"
        #expect(episode.byline == "Show")
        episode.indexNumber = 4
        episode.parentIndexNumber = 1
        #expect(episode.byline == "Show · S1:E4")
        var movie = Item(id: "m", name: "Dracula", type: .movie)
        #expect(movie.byline == nil)
        movie.productionYear = 1931
        #expect(movie.byline == "1931")
    }

    @Test func wideImageKinds() {
        var episode = Item(id: "e", name: "Pilot", type: .episode)
        #expect(episode.wideImageKinds == [.thumb, .backdrop, .primary])
        episode.imageTags = ["Primary": "tag"]
        #expect(episode.wideImageKinds == [.primary, .thumb, .backdrop])
        #expect(Item(id: "m", name: "Dracula", type: .movie).wideImageKinds == [.backdrop, .thumb, .primary])
    }

    static func source(video: MediaStream?, audio: [MediaStream] = []) -> MediaSource {
        MediaSource(id: "ms", mediaStreams: [video].compactMap { $0 } + audio)
    }
}
