import Foundation
import Testing
@testable import ServerKit

@Suite struct ServerAddressTests {
    @Test(arguments: [
        ("prattle:8096", "http://prattle:8096"),
        ("https://jf.example.com/", "https://jf.example.com"),
        ("  demo.jellyfin.org/stable/ ", "http://demo.jellyfin.org/stable"),
    ])
    func normalises(input: String, expected: String) throws {
        #expect(try URL.jellyfinServer(input).absoluteString == expected)
    }

    @Test func rejectsGarbage() {
        #expect(throws: JellyfinError.self) { try URL.jellyfinServer("ftp://nope") }
        #expect(throws: JellyfinError.self) { try URL.jellyfinServer("") }
    }
}

@Suite struct TransportTests {
    let device = DeviceIdentity(device: "Kieran\u{2019}s \"iPhone\" +1", deviceID: "abc", version: "1.0")

    @Test func authorizationHeaderPercentEncodesValues() {
        #expect(device.authorization(token: "t0k") ==
            #"MediaBrowser Client="imbue", Device="Kieran%E2%80%99s%20%22iPhone%22%20%2B1", DeviceId="abc", Version="1.0", Token="t0k""#)
    }

    @Test(arguments: [
        ("https://host/jf", "/Videos/1/ms/Subtitles/2/0/Stream.srt?ApiKey=secret", "https://host/jf/Videos/1/ms/Subtitles/2/0/Stream.srt"),
        ("http://host:8096", "/Videos/1/Stream.srt?api_key=x&b=1", "http://host:8096/Videos/1/Stream.srt?b=1"),
        ("http://host:8096", "https://cdn.example/sub.srt", "https://cdn.example/sub.srt"),
    ])
    func resolvesDeliveryURLWithoutToken(server: String, path: String, expected: String) {
        let transport = Transport(server: URL(string: server)!, device: device, token: nil, urlSession: .shared)
        #expect(transport.resolve(path)?.absoluteString == expected)
    }

    @Test(arguments: [("SeriesId", "seriesID"), ("DeliveryUrl", "deliveryURL"), ("Id", "id"), ("IsHD", "isHD"), ("ImageTags", "imageTags")])
    func keyNamesRoundTrip(wire: String, swift: String) {
        #expect(JSON.swiftName(wire) == swift)
        #expect(JSON.wireName(swift) == wire)
    }

    @Test func urlKeepsBasePathAndDropsNilQuery() {
        let transport = Transport(server: URL(string: "https://host/base")!, device: device, token: nil, urlSession: .shared)
        let url = transport.url("Items/1", ["b": "2", "a": nil, "c": "x y"])
        #expect(url.absoluteString == "https://host/base/Items/1?b=2&c=x%20y")
    }

    @Test func encodesPascalCase() throws {
        struct Body: Encodable { let itemID = "1"; let positionTicks: Int64 = 5 }
        let json = String(decoding: try JSON.encoder.encode(Body()), as: UTF8.self)
        #expect(json.contains(#""ItemId":"1""#))
        #expect(json.contains(#""PositionTicks":5"#))
    }
}

@Suite struct DecodingTests {
    static let episode = #"""
    {
      "Name": "Pilot", "Id": "ep1", "Type": "Episode", "IndexNumber": 1, "ParentIndexNumber": 2,
      "SeriesId": "show", "SeriesPrimaryImageTag": "stag", "RunTimeTicks": 26000000000,
      "PremiereDate": "2009-12-17T00:00:00.0000000Z",
      "UserData": { "PlaybackPositionTicks": 600000000, "Played": false, "IsFavorite": true },
      "ImageTags": { "Thumb": "ttag" }, "SomethingNew": [1, 2, 3],
      "MediaSources": [{
        "Id": "ms1", "Container": "mkv", "DefaultAudioStreamIndex": 2, "DefaultSubtitleStreamIndex": 0,
        "MediaStreams": [
          { "Index": 0, "Type": "Subtitle", "IsExternal": true, "Codec": "srt", "DeliveryUrl": "/Videos/ep1/ms1/Subtitles/0/0/Stream.srt" },
          { "Index": 1, "Type": "Video", "Codec": "hevc", "VideoRangeType": "DOVIWithHDR10" },
          { "Index": 2, "Type": "Audio", "Codec": "eac3", "Language": "eng", "Channels": 6 },
          { "Index": 3, "Type": "Subtitle", "Codec": "PGSSUB", "Language": "eng" },
          { "Index": 5, "Type": "Audio", "Codec": "truehd", "Language": "jpn" },
          { "Index": 6, "Type": "Lyric" }
        ]
      }]
    }
    """#

    @Test func decodesEpisode() throws {
        let item = try JSON.decoder.decode(Item.self, from: Data(Self.episode.utf8))
        #expect(item.type == .episode)
        #expect(item.episodeLabel == "S2:E1")
        #expect(item.runtime == 2600)
        #expect(item.userData?.resumePosition == 60)
        #expect(item.premiereDate != nil)
        #expect(item.mediaSources?.first?.streams.last?.type == .other)
    }

    @Test func mapsJellyfinIndexToContainerIndex() throws {
        let item = try JSON.decoder.decode(Item.self, from: Data(Self.episode.utf8))
        let source = item.mediaSources![0]
        let sidecar = SidecarSubtitle(streamIndex: 0, url: URL(string: "http://x/0.srt")!, name: "srt", language: nil)
        let plan = PlaybackPlan(item: item, mediaSource: source, delivery: .directPlay,
                                streamURL: URL(string: "http://x")!, headers: [:], playSessionID: nil, startPosition: nil,
                                sidecarSubtitles: [sidecar], audioStream: nil, subtitleStream: nil)
        #expect(plan.containerIndex(of: 1) == 0)
        #expect(plan.containerIndex(of: 2) == 1)
        #expect(plan.containerIndex(of: 3) == 2)
        #expect(plan.containerIndex(of: 5) == 4, "a hidden embedded stream at 4 still occupies container index 3")
        #expect(plan.containerIndex(of: 0) == nil)
        #expect(plan.containerIndex(of: 4) == nil)
        let streams = source.streams
        #expect(plan.route(of: streams[0]) == .sidecar(ordinal: 0))
        #expect(plan.route(of: streams[3]) == .embedded(containerIndex: 2))
        var burned = streams[3]
        burned.deliveryMethod = "Encode"
        #expect(plan.route(of: burned) == .burnedIn)
    }

    @Test func imageURLFallsBackToSeriesPoster() throws {
        let item = try JSON.decoder.decode(Item.self, from: Data(Self.episode.utf8))
        let url = client(server: "https://host/jf").imageURL(item, maxWidth: 300)
        #expect(url?.absoluteString == "https://host/jf/Items/show/Images/Primary?maxWidth=300&quality=90&tag=stag")
        #expect(client(server: "https://host/jf").imageURL(item, kind: .thumb, maxWidth: 300)?.absoluteString
            == "https://host/jf/Items/ep1/Images/Thumb?maxWidth=300&quality=90&tag=ttag")
    }

    @Test func logoAndThumbFallBackToParent() throws {
        let json = #"{ "Name": "Pilot", "Id": "ep1", "Type": "Episode", "SeriesId": "show", "CriticRating": 87,"#
            + #" "ParentLogoItemId": "show", "ParentLogoImageTag": "ltag", "SeriesThumbImageTag": "sthumb" }"#
        let item = try JSON.decoder.decode(Item.self, from: Data(json.utf8))
        #expect(item.criticRating == 87)
        #expect(client(server: "https://host").imageURL(item, kind: .logo, maxWidth: 300)?.absoluteString
            == "https://host/Items/show/Images/Logo?maxWidth=300&quality=90&tag=ltag")
        #expect(client(server: "https://host").imageURL(item, kind: .thumb, maxWidth: 300)?.absoluteString
            == "https://host/Items/show/Images/Thumb?maxWidth=300&quality=90&tag=sthumb")
    }

    @Test func decodesFileInfo() throws {
        let json = #"{ "Id": "ms", "Path": "/media/Dracula (1931).mp4", "Size": 2459673631, "Bitrate": 4405747, "MediaStreams": ["#
            + #"{ "Index": 0, "Type": "Video", "Codec": "h264", "RealFrameRate": 23.976025, "AverageFrameRate": 23.97 },"#
            + #"{ "Index": 1, "Type": "Audio", "Codec": "truehd", "ChannelLayout": "7.1", "BitRate": 4000000 }] }"#
        let source = try JSON.decoder.decode(MediaSource.self, from: Data(json.utf8))
        #expect(source.path == "/media/Dracula (1931).mp4")
        #expect(source.streams(.video).first?.realFrameRate == 23.976025)
        #expect(source.streams(.audio).first?.channelLayout == "7.1")
        #expect(source.streams(.audio).first?.bitRate == 4_000_000)
    }

    func client(server: String) -> JellyfinClient {
        JellyfinClient(session: Session(server: URL(string: server)!, serverName: "s", user: User(id: "u", name: "n"),
                                        accessToken: "t", device: DeviceIdentity(device: "d", deviceID: "i", version: "1")))
    }
}

@Suite struct ServerCandidateTests {
    @Test func bareHostTriesJellyfinPortsAndProxies() throws {
        #expect(try URL.jellyfinCandidates("prattle").map(\.absoluteString)
            == ["http://prattle:8096", "https://prattle", "https://prattle:8920", "http://prattle"])
    }

    @Test func explicitPortOrSchemeIsRespected() throws {
        #expect(try URL.jellyfinCandidates("prattle:8096").map(\.absoluteString) == ["http://prattle:8096"])
        #expect(try URL.jellyfinCandidates("https://jf.example.com/base").map(\.absoluteString)
            == ["https://jf.example.com/base", "https://jf.example.com:8920/base"])
    }

    /// `IMBUE_FIND=prattle swift test --filter findsATypedServer` resolves any address the way the login screen does.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_FIND"] != nil))
    func findsATypedServer() async throws {
        let start = ContinuousClock.now
        let found = try await JellyfinClient.findServer(ProcessInfo.processInfo.environment["IMBUE_FIND"]!,
                                                        device: DeviceIdentity(device: "t", deviceID: "t", version: "0"))
        print("found \(found.info.serverName) at \(found.address) in \(ContinuousClock.now - start)")
    }

    @Test func findsTheDemoServerWithoutAScheme() async throws {
        guard ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil else { return }
        let found = try await JellyfinClient.findServer("demo.jellyfin.org/stable", device: DeviceIdentity(device: "t", deviceID: "t", version: "0"))
        #expect(found.address.absoluteString == "https://demo.jellyfin.org/stable")
    }
}
