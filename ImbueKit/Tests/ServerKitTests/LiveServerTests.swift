import Foundation
import Testing
@testable import ServerKit

/// Runs against a real server: `IMBUE_SERVER=https://demo.jellyfin.org/stable IMBUE_USER=demo swift test`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil))
struct LiveServerTests {
    let env = ProcessInfo.processInfo.environment

    func signIn() async throws -> JellyfinClient {
        let session = try await JellyfinClient.login(
            server: try URL.jellyfinServer(env["IMBUE_SERVER"]!),
            username: env["IMBUE_USER"] ?? "demo",
            password: env["IMBUE_PASSWORD"] ?? "",
            device: DeviceIdentity(device: "imbue tests", deviceID: "imbue-tests-\(UUID().uuidString)", version: "0.0.0"))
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

        let plan = try await client.playbackPlan(for: detail)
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
        let original = try await client.playbackPlan(for: try #require(movies.first))
        let heavy = try await movies.asyncFirst { try await client.item($0.id).mediaSources?.first?.bitrate ?? 0 > 2_000_000 }
        let movie = try #require(heavy, "no movie over 2 Mb/s to cap")
        #expect(original.delivery == .directPlay)

        let plan = try await client.playbackPlan(for: movie, quality: .capped(megabits: 1))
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
        if let view = views.first { _ = try await client.latest(in: view.id) }

        let shows = try await client.items(ItemQuery(types: [.series], recursive: true, limit: 1))
        if let show = shows.items.first {
            let seasons = try await client.seasons(of: show.id)
            let season = try #require(seasons.first)
            let episodes = try await client.episodes(of: show.id, season: season.id)
            #expect(!episodes.isEmpty)
        }
        let results = try await client.search("the")
        #expect(!results.isEmpty)
    }
}

extension Sequence where Element: Sendable {
    func asyncFirst(where predicate: (Element) async throws -> Bool) async rethrows -> Element? {
        for element in self where try await predicate(element) { return element }
        return nil
    }
}
