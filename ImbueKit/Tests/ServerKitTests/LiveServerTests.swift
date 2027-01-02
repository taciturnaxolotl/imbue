import Foundation
import Testing
@testable import ServerKit

/// Runs against a real server: `IMBUE_SERVER=https://demo.jellyfin.org/stable IMBUE_USER=demo swift test`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil))
struct LiveServerTests {
    let env = ProcessInfo.processInfo.environment

    func signIn() async throws -> JellyfinClient {
        let device = DeviceIdentity(device: "imbue tests", deviceID: "imbue-tests-\(UUID().uuidString)", version: "0.0.0")
        let session = try await JellyfinClient.login(
            to: try await ServerDiscovery.find(env["IMBUE_SERVER"]!, device: device),
            username: env["IMBUE_USER"] ?? "demo",
            password: env["IMBUE_PASSWORD"] ?? "",
            device: device)
        return JellyfinClient(session: session)
    }

    @Test func browseAndPlan() async throws {
        let client = try await signIn()
        let views = try await client.views()
        #expect(!views.isEmpty)

        let movies = try await client.items(ItemQuery(types: [.movie], recursive: true, limit: 5))
        #expect(movies.totalRecordCount > 0)
        let movie = try #require(movies.items.first)
        #expect(client.imageURL(movie, maxWidth: 200) != nil)

        let detail = try await client.item(movie.id)
        #expect(detail.mediaSources?.isEmpty == false)

        let plan = try await client.playbackPlan(PlaybackRequest(item: detail), quality: .original)
        #expect(plan.streamURL.absoluteString.contains("static=true"))
        #expect(plan.mediaSource.streams.contains { $0.type == .video })
        for sidecar in plan.sidecarSubtitles {
            var request = URLRequest(url: sidecar.url)
            plan.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let (_, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 200, "sidecar \(sidecar.url)")
        }

        var range = URLRequest(url: plan.streamURL)
        plan.headers.forEach { range.setValue($1, forHTTPHeaderField: $0) }
        range.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.data(for: range)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(bytes.count == 1024)

        let progress = PlaybackProgress(plan: plan, position: 12, isPaused: false,
                                        audioStreamIndex: plan.audioStream?.index, subtitleStreamIndex: nil)
        try await client.report(.start, progress)
        try await client.report(.progress, progress)
        try await client.report(.stop, progress)
    }

    @Test func transcodesUnderACap() async throws {
        let client = try await signIn()
        #expect(try await client.measureBandwidth() > 0)
        let movies = try await client.items(ItemQuery(types: [.movie], recursive: true, limit: 20)).items
        let heavy = try await movies.asyncFirst { try await client.item($0.id).mediaSources?.first?.bitrate ?? 0 > 2_000_000 }
        let movie = try #require(heavy, "no movie over 2 Mb/s to cap")
        let original = try await client.playbackPlan(PlaybackRequest(item: movie), quality: .original)
        #expect(original.delivery == .directPlay)

        let plan = try await client.playbackPlan(PlaybackRequest(item: movie), quality: .capped(megabits: 1))
        #expect(plan.delivery == .transcode(maxBitrate: 1_000_000), "stream url \(plan.streamURL)")
        var request = URLRequest(url: plan.streamURL)
        plan.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (body, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body.prefix(7), as: UTF8.self) == "#EXTM3U")
    }

    @Test func homeRowsAndShows() async throws {
        let client = try await signIn()
        _ = try await client.resume()
        _ = try await client.nextUp()
        let views = try await client.views()
        let library = try #require(views.first { $0.collectionType == .movies })
        let movies = try await client.items(ItemQuery(parentID: library.id, types: [.movie], recursive: true, limit: 1))
        let latest = try await client.latest(in: library)
        #expect(latest.count == min(movies.totalRecordCount, 20), "watched movies belong in Latest too")
        let watched = latest.map { $0.userData?.played == true }
        #expect(watched == watched.filter { !$0 } + watched.filter { $0 }, "unwatched movies lead")

        _ = try await client.home()

        let shows = try await client.items(ItemQuery(types: [.series], recursive: true, limit: 1))
        if let show = shows.items.first {
            let seasons = try await client.seasons(of: show.id)
            let season = try #require(seasons.first)
            let episodes = try await client.episodes(of: show.id, season: season.id)
            #expect(!episodes.isEmpty)
            let detail = try await client.detail(for: show)
            #expect(detail.seasons.count == seasons.count)
            #expect(detail.nextEpisode != nil)
        }
        #expect(!(try await client.searchIndex().search("the").isEmpty))
    }
}

extension Sequence where Element: Sendable {
    func asyncFirst(where predicate: (Element) async throws -> Bool) async rethrows -> Element? {
        for element in self where try await predicate(element) { return element }
        return nil
    }
}
