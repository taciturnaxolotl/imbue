import Foundation
import ServerKit
import Testing
@testable import DownloadKit

/// Downloads a real transcode with two forced interruptions and stitches it, plus an uninterrupted reference
/// prefix, for checking with ffprobe. Run through `scripts/live-download-test.sh`, which supplies the server.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["IMBUE_SERVER"] != nil))
struct LiveServerDownloadTests {
    let env = ProcessInfo.processInfo.environment

    @Test func resumesATranscodeByStitching() async throws {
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
        #expect(try await client.account().canDownload)

        let episodes = try await client.items(ItemQuery(types: [.episode], recursive: true, sort: .name, limit: 50)).items
        let id = try #require(env["IMBUE_ITEM"] ?? episodes.first?.id)
        let item = try await client.item(id)
        let source = try #require(item.mediaSources?.first)
        let transcode = FileTranscode(maxWidth: 640, videoBitrate: 400_000, audioBitrate: 64_000, audioChannels: 2,
                                      audioStreamIndex: source.audioStream?.index, burnInSubtitle: nil)
        let out = URL(filePath: env["IMBUE_OUT"] ?? NSTemporaryDirectory()).appending(path: "stitched.mp4")
        let reference = out.deletingLastPathComponent().appending(path: "reference.mp4")
        try? FileManager.default.removeItem(at: out)

        // Two interrupted parts, then one that runs to the end.
        var checkpoint = TranscodeCheckpoint()
        for limit in [3_000_000, 3_000_000, Int.max] {
            let url = client.transcodeURL(id, source: source.id, transcode, from: checkpoint.resumeTime)
            let writer = try FragmentWriter(file: out, from: checkpoint)
            try await stream(url, headers: client.headers, limit: limit) { try writer.append($0) }
            writer.close()
            print("part ended at \(writer.checkpoint.resumeTime)s, \(writer.checkpoint.length) bytes, next sequence \(writer.checkpoint.nextSequence)")
            #expect(writer.checkpoint.length > checkpoint.length)
            checkpoint = writer.checkpoint
        }
        #expect(abs(checkpoint.resumeTime - (item.runtime ?? 0)) < 2)

        // The same transcode uninterrupted, as far as the second stitch and a little past it.
        let prefix = try FragmentWriter(file: reference, from: TranscodeCheckpoint())
        try await stream(client.transcodeURL(id, source: source.id, transcode, from: 0), headers: client.headers, limit: 7_500_000) {
            try prefix.append($0)
        }
        prefix.close()
    }

    /// Feeds the response to `consume` in 64 KB pieces, stopping after about `limit` bytes.
    private func stream(_ url: URL, headers: [String: String], limit: Int, consume: (Data) throws -> Void) async throws {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        var chunk = Data()
        var total = 0
        for try await byte in bytes {
            chunk.append(byte)
            guard chunk.count == 65_536 else { continue }
            try consume(chunk)
            total += chunk.count
            chunk.removeAll(keepingCapacity: true)
            if total >= limit { return }
        }
        try consume(chunk)
    }
}
