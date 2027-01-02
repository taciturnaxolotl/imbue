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
        #expect(transport.absolute(path, keepingToken: false)?.absoluteString == expected)
    }

    @Test func keepsQueriesVerbatimIncludingRepeatedKeys() {
        let transport = Transport(server: URL(string: "https://host/jf/")!, device: device, token: nil, urlSession: .shared)
        #expect(transport.absolute("/videos/1/master.m3u8?a=1&a=2&ApiKey=t&x=%2F", keepingToken: true)?.absoluteString
            == "https://host/jf/videos/1/master.m3u8?a=1&a=2&ApiKey=t&x=%2F")
        #expect(transport.absolute("Videos/1/Stream.srt?b=2&b=1&ApiKey=s", keepingToken: false)?.absoluteString
            == "https://host/jf/Videos/1/Stream.srt?b=2&b=1")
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
        let plan = PlaybackPlan(request: PlaybackRequest(item: item), mediaSource: source, delivery: .directPlay,
                                streamURL: URL(string: "http://x")!, headers: [:], playSessionID: nil,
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
        burned.deliveryMethod = .encode
        #expect(plan.route(of: burned) == nil, "a direct play can't burn in")
    }

    @Test func imageURLFallsBackToSeriesPoster() throws {
        let item = try JSON.decoder.decode(Item.self, from: Data(Self.episode.utf8))
        let url = client(server: "https://host/jf").imageURL(item, maxWidth: 300)
        #expect(url?.absoluteString == "https://host/jf/Items/show/Images/Primary?maxWidth=300&quality=90&tag=stag")
        #expect(client(server: "https://host/jf").imageURL(item, kind: .thumb, maxWidth: 300)?.absoluteString
            == "https://host/jf/Items/ep1/Images/Thumb?maxWidth=300&quality=90&tag=ttag")
        #expect(client(server: "https://host/jf").imageURL(item, preferring: [.logo, .backdrop, .thumb], maxWidth: 300)?.absoluteString
            == "https://host/jf/Items/ep1/Images/Thumb?maxWidth=300&quality=90&tag=ttag")
        #expect(client(server: "https://host/jf").imageURL(item, preferring: [.logo], maxWidth: 300) == nil)
        #expect(item.hasImage(.thumb) && !item.hasImage(.primary) && !item.hasImage(.backdrop))
    }

    @Test func decodesUnknownWireStringsAsOther() throws {
        let json = #"{ "Name": "Lib", "Id": "l", "Type": "CollectionFolder", "CollectionType": "tvshows" }"#
        #expect(try JSON.decoder.decode(Item.self, from: Data(json.utf8)).collectionType == .tvShows)
        let odd = #"{ "Name": "Lib", "Id": "l", "Type": "Hologram", "CollectionType": "holograms" }"#
        let item = try JSON.decoder.decode(Item.self, from: Data(odd.utf8))
        #expect(item.type == .other && item.collectionType == .other)
        let stream = #"{ "Index": 0, "Type": "Subtitle", "DeliveryMethod": "Encode" }"#
        #expect(try JSON.decoder.decode(MediaStream.self, from: Data(stream.utf8)).deliveryMethod == .encode)
    }

    @Test func webURLKeepsTheBasePath() {
        let item = Item(id: "abc", name: "n", type: .movie)
        #expect(client(server: "https://host/jf/").webURL(for: item)?.absoluteString == "https://host/jf/web/#/details?id=abc")
        #expect(client(server: "http://host:8096").webURL(for: item)?.absoluteString == "http://host:8096/web/#/details?id=abc")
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
        #expect(try URL.jellyfinCandidates("http://prattle:8096").map(\.absoluteString) == ["http://prattle:8096"])
        #expect(try URL.jellyfinCandidates("https://jf.example.com/base").map(\.absoluteString)
            == ["https://jf.example.com/base", "https://jf.example.com:8920/base"])
    }

    @Test func portWithoutSchemeTriesBoth() throws {
        #expect(try URL.jellyfinCandidates("prattle:8920").map(\.absoluteString) == ["http://prattle:8920", "https://prattle:8920"])
    }

    /// `IMBUE_FIND=prattle swift test --filter findsATypedServer` resolves any address the way the login screen does.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_FIND"] != nil))
    func findsATypedServer() async throws {
        let start = ContinuousClock.now
        let found = try await ServerDiscovery.find(ProcessInfo.processInfo.environment["IMBUE_FIND"]!,
                                                   device: DeviceIdentity(device: "t", deviceID: "t", version: "0"))
        print("found \(found.info.serverName) at \(found.address) in \(ContinuousClock.now - start)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil))
    func findsTheDemoServerWithoutAScheme() async throws {
        let found = try await ServerDiscovery.find("demo.jellyfin.org/stable", device: DeviceIdentity(device: "t", deviceID: "t", version: "0"))
        #expect(found.address.absoluteString == "https://demo.jellyfin.org/stable")
    }
}

@Suite struct ModelTests {
    static func item(_ data: UserData?, type: Item.Kind = .movie, runtime: TimeInterval? = 100) -> Item {
        var item = Item(id: "1", name: "n", type: type)
        item.runTimeTicks = runtime.map(Ticks.ticks)
        item.userData = data
        return item
    }

    @Test func progressAndRemaining() {
        let started = Self.item(UserData(playbackPositionTicks: Ticks.ticks(25)))
        #expect(started.playedFraction == 0.25)
        #expect(started.remaining == 75)
        #expect(!started.isUnwatched)
        #expect(Self.item(UserData(playbackPositionTicks: Ticks.ticks(25), playedPercentage: 40)).playedFraction == 0.4)
        #expect(Self.item(UserData(playbackPositionTicks: Ticks.ticks(25), played: true)).playedFraction == nil)
        #expect(Self.item(UserData(playbackPositionTicks: Ticks.ticks(25)), runtime: nil).remaining == nil)
        #expect(Self.item(nil).remaining == nil)
    }

    @Test func unwatched() {
        #expect(Self.item(nil).isUnwatched)
        #expect(!Self.item(UserData(played: true)).isUnwatched)
        #expect(Self.item(UserData(unplayedItemCount: 3), type: .series).isUnwatched)
        #expect(Self.item(UserData(playedPercentage: 30, unplayedItemCount: 3), type: .series).isUnwatched)
        #expect(!Self.item(UserData(unplayedItemCount: 0, played: true), type: .series).isUnwatched)
        #expect(!Self.item(nil, type: .boxSet).isUnwatched)
    }

    static func episode(_ id: String, season: Int = 1, number: Int, _ data: UserData? = nil) -> Item {
        var episode = Item(id: id, name: id, type: .episode)
        episode.parentIndexNumber = season
        episode.indexNumber = number
        episode.runTimeTicks = Ticks.ticks(100)
        episode.userData = data
        return episode
    }

    @Test func nextEpisodeInSeason() {
        let watched = Self.episode("1", number: 1, UserData(played: true))
        let unplayed = Self.episode("2", number: 2)
        let started = Self.episode("3", number: 3, UserData(playbackPositionTicks: Ticks.ticks(30)))
        #expect(Item.next(in: [watched, unplayed, started])?.id == "3")
        #expect(Item.next(in: [watched, unplayed])?.id == "2")
        #expect(Item.next(in: [watched, Self.episode("4", number: 4, UserData(played: true))])?.id == "1")
        #expect(Item.next(in: []) == nil)
    }

    @Test func followingEpisode() {
        let special = Self.episode("s", season: 0, number: 1)
        let first = Self.episode("1", number: 1), last = Self.episode("2", number: 2, UserData(played: true))
        let second = Self.episode("3", season: 2, number: 1)
        let all = [special, second, last, first]
        #expect(first.following(in: all)?.id == "2")
        #expect(last.following(in: all)?.id == "3")
        #expect(second.following(in: all) == nil)
        #expect(special.following(in: all) == nil)
        #expect(Self.item(nil).following(in: all) == nil)
    }

    @Test func focusedEpisodeStaysUntilFinished() {
        let next = Self.episode("2", number: 2)
        let detail = ItemDetail(item: Self.item(nil, type: .series), seasons: [], nextEpisode: next, similar: [])
        let opened = Self.episode("1", number: 1)
        let started = Self.episode("1", number: 1, UserData(playbackPositionTicks: Ticks.ticks(30)))
        let watched = Self.episode("1", number: 1, UserData(played: true))
        #expect(detail.focused(on: opened, fresh: started).nextEpisode == started)
        #expect(detail.focused(on: opened, fresh: nil).nextEpisode == opened)
        #expect(detail.focused(on: opened, fresh: watched).nextEpisode == next)
        #expect(detail.focused(on: watched, fresh: watched).nextEpisode == watched)
    }

    @Test func airingOrderPutsSpecialsLast() {
        let episodes = [Self.episode("s", season: 0, number: 1), Self.episode("b", season: 2, number: 1), Self.episode("a", season: 1, number: 9)]
        #expect(episodes.sorted { $0.airingOrder.lexicographicallyPrecedes($1.airingOrder) }.map(\.id) == ["a", "b", "s"])
    }

    @Test func kinds() {
        #expect(Item.Kind.season.isTV && !Item.Kind.movie.isTV)
        #expect(Item.Kind.series.hasDetailPage && Item.Kind.trailer.hasDetailPage)
        #expect(!Item.Kind.boxSet.hasDetailPage && !Item.Kind.collectionFolder.hasDetailPage)
    }
}

@Suite struct NegotiationTests {
    @Test func transcodesOnlyWhatTheCapOrLinkCannotCarry() {
        #expect(StreamingQuality.original.transcodeCap(bitrate: 80_000_000, link: 1) == nil)
        #expect(StreamingQuality.capped(megabits: 8).transcodeCap(bitrate: 20_000_000, link: nil) == 8_000_000)
        #expect(StreamingQuality.capped(megabits: 8).transcodeCap(bitrate: 6_000_000, link: nil) == nil)
        #expect(StreamingQuality.capped(megabits: 8).transcodeCap(bitrate: 6_500_000, link: nil) == 8_000_000, "inside the headroom")
        #expect(StreamingQuality.capped(megabits: 8).transcodeCap(bitrate: 6_100_000, link: nil) == nil)
    }

    /// Under the cap but inside the headroom, the server would direct play a transcode request that still allowed it.
    @Test func eachAskAllowsOnlyItsDelivery() throws {
        let request = PlaybackRequest(item: Item(id: "1", name: "n", type: .movie))
        let transcode = String(decoding: try JSON.encoder.encode(PlaybackInfoBody(request, delivery: .transcode(maxBitrate: 8_000_000), userID: "u")),
                               as: UTF8.self)
        #expect(transcode.contains(#""EnableDirectPlay":false"#) && transcode.contains(#""EnableDirectStream":false"#))
        #expect(transcode.contains(#""EnableTranscoding":true"#))
        let direct = String(decoding: try JSON.encoder.encode(PlaybackInfoBody(request, delivery: .directPlay, userID: "u")), as: UTF8.self)
        #expect(direct.contains(#""EnableDirectPlay":true"#) && direct.contains(#""EnableDirectStream":true"#))
        #expect(direct.contains(#""EnableTranscoding":false"#))
        #expect(StreamingQuality.capped(megabits: 8).transcodeCap(bitrate: nil, link: nil) == nil)
        #expect(StreamingQuality.auto.transcodeCap(bitrate: 20_000_000, link: 10_000_000) == 7_000_000)
        #expect(StreamingQuality.auto.transcodeCap(bitrate: 20_000_000, link: 100_000_000) == nil)
        #expect(StreamingQuality.auto.transcodeCap(bitrate: 20_000_000, link: nil) == nil, "an unmeasured link plays the original")
    }

    @Test func subtitlesOffRewritesTheStreamURL() {
        let url = URL(string: "https://host/videos/1/master.m3u8?SubtitleStreamIndex=3&SubtitleMethod=Encode&a=1&a=2&ApiKey=t")!
        #expect(PlaybackPlan.subtitlesOff(url).absoluteString == "https://host/videos/1/master.m3u8?SubtitleStreamIndex=-1&a=1&a=2&ApiKey=t")
    }

    @Test func subtitleChoiceOnTheWire() {
        #expect(SubtitleChoice.serverDefault.wireIndex == nil)
        #expect(SubtitleChoice.off.wireIndex == -1)
        #expect(SubtitleChoice.stream(4).wireIndex == 4)
    }

    @Test func profilesAskForTheRightSubtitleMethods() throws {
        let direct = String(decoding: try JSON.encoder.encode(DeviceProfile(.directPlay)), as: UTF8.self)
        #expect(direct.contains(#""Method":"Embed""#) && !direct.contains(#""Method":"Encode""#))
        let transcode = String(decoding: try JSON.encoder.encode(DeviceProfile(.transcode(maxBitrate: 5))), as: UTF8.self)
        #expect(transcode.contains(#""Method":"Encode""#) && !transcode.contains(#""Method":"Embed""#))
        #expect(transcode.contains(#""MaxStreamingBitrate":5"#))
    }
}
