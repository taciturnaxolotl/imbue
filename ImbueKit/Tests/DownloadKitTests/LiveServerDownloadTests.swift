import Foundation
import ServerKit
import Testing
@testable import DownloadKit

/// Downloads a real transcode's first segments out of order, so the server restarts its transcode twice, and
/// assembles them, plus a plain concatenation to compare, for checking with ffprobe. Run through
/// `scripts/live-download-test.sh`, which supplies the server.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil))
struct LiveServerDownloadTests {
    let env = ProcessInfo.processInfo.environment

    @Test func assemblesSegmentsFetchedAcrossRestarts() async throws {
        let device = DeviceIdentity(device: "imbue tests", deviceID: "imbue-tests-\(UUID().uuidString)", version: "0.0.0")
        let session = try await JellyfinClient.login(to: try await ServerDiscovery.find(env["IMBUE_SERVER"]!, device: device),
                                                     username: env["IMBUE_USER"] ?? "", password: env["IMBUE_PASSWORD"] ?? "", device: device)
        let client = JellyfinClient(session: session)
        do {
            try await download(with: client)
        } catch {
            await client.logout()
            throw error
        }
        await client.logout()
    }

    private func download(with client: JellyfinClient) async throws {
        let episodes = try await client.items(ItemQuery(types: [.episode], recursive: true, sort: .name, limit: 50)).items
        let id = try #require(env["IMBUE_ITEM"] ?? episodes.first?.id)
        let item = try await client.item(id)
        let source = try #require(item.mediaSources?.first)
        let transcode = FileTranscode(maxWidth: 640, videoBitrate: 400_000, audioBitrate: 64_000, audioChannels: 2,
                                      audioStreamIndex: source.audioStream?.index, burnInSubtitle: nil)
        let out = URL(filePath: env["IMBUE_OUT"] ?? NSTemporaryDirectory(), directoryHint: .isDirectory)
        let http = URLSession(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 600
            return configuration
        }())

        // The first few segments only, as if the item ended there.
        let url = client.transcodePlaylistURL(id, source: source.id, transcode, segmentLength: SegmentedTranscode.segmentLength)
        let full = try SegmentedTranscode(playlist: String(decoding: try await fetch(url, client: client, http: http), as: UTF8.self))
        let count = min(Int(env["IMBUE_PARTS"] ?? "") ?? 7, full.parts.count)
        let lines = full.parts.prefix(count).enumerated().map { $0 == 0 ? "#EXT-X-MAP:URI=\"\($1.uri)\"" : "#EXTINF:\($1.duration),\n\($1.uri)" }
        var segmented = try SegmentedTranscode(playlist: lines.joined(separator: "\n"))

        // A jump ahead to segment 4 restarts the transcode there, the step back to 3 restarts it again.
        let order = [0, 1, 2, 3, 5, 4] + Array(6..<count)
        for part in order where part < count && !FileManager.default.fileExists(atPath: out.appending(path: SegmentedTranscode.file(part)).path) {
            let started = Date.now
            let data = try await fetch(try #require(client.transcodeSegmentURL(id, uri: segmented.parts[part].uri)), client: client, http: http)
            try data.write(to: out.appending(path: SegmentedTranscode.file(part)))
            print("part \(part): \(data.count) bytes in \(String(format: "%.1f", Date.now.timeIntervalSince(started))) s")
        }

        // Assembly deletes each part it takes in, so it works on copies, leaving the downloads for another run.
        let work = out.appending(path: "work", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let raw = out.appending(path: "raw.mp4")
        FileManager.default.createFile(atPath: raw.path, contents: nil)
        let rawHandle = try FileHandle(forWritingTo: raw)
        let assembled = out.appending(path: "assembled.mp4")
        try? FileManager.default.removeItem(at: assembled)
        var landed = 0
        while let part = segmented.next {
            let cached = out.appending(path: SegmentedTranscode.file(part))
            if part < landed {
                // Assembly found the segment before short and wants it again, from a fresh transcode.
                print("refetching from part \(part)")
                for stale in part..<landed { try? FileManager.default.removeItem(at: out.appending(path: SegmentedTranscode.file(stale))) }
            }
            if !FileManager.default.fileExists(atPath: cached.path) {
                let data = try await fetch(try #require(client.transcodeSegmentURL(id, uri: segmented.parts[part].uri)), client: client, http: http)
                try data.write(to: cached)
            }
            let data = try Data(contentsOf: cached)
            if part >= landed { try rawHandle.write(contentsOf: data) }
            try data.write(to: work.appending(path: SegmentedTranscode.file(part)))
            segmented.landed(part, bytes: Int64(data.count))
            landed = max(landed, part + 1)
            try segmented.append(into: assembled) { work.appending(path: SegmentedTranscode.file($0)) }
        }
        try rawHandle.close()
        #expect(segmented.isComplete)
        print("expected about \(segmented.expectedBytes ?? 0) bytes for \(count - 1) segments, assembled \(segmented.length)")
    }

    private func fetch(_ url: URL, client: JellyfinClient, http: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        client.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await http.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        return data
    }
}
