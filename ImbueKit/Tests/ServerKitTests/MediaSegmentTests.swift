import Foundation
import Testing
@testable import ServerKit

@Suite struct MediaSegmentTests {
    static let json = #"""
    { "Items": [
      { "Id": "a", "ItemId": "ep1", "Type": "Intro", "StartTicks": 50000000, "EndTicks": 900000000 },
      { "Id": "b", "ItemId": "ep1", "Type": "Outro", "StartTicks": 24000000000, "EndTicks": 26000000000 },
      { "Id": "c", "ItemId": "ep1", "Type": "Unknown", "StartTicks": 0, "EndTicks": 10 },
      { "Id": "d", "ItemId": "ep1", "Type": "Interlude", "StartTicks": 0, "EndTicks": 10 }
    ], "TotalRecordCount": 4, "StartIndex": 0 }
    """#

    static func segments() throws -> [MediaSegment] {
        try JSON.decoder.decode(Page<MediaSegment>.self, from: Data(json.utf8)).items
    }

    @Test func decodesKindsAndTicks() throws {
        let segments = try Self.segments()
        #expect(segments.map(\.type) == [.intro, .outro, .other, .other])
        #expect(segments[0].start == 5)
        #expect(segments[0].end == 90)
        #expect(segments[0].skipTitle == "Skip Intro")
        #expect(segments[1].skipTitle == "Skip Credits")
    }

    @Test(arguments: [(0.0, nil), (5, "a"), (89.9, "a"), (90, nil), (2400, "b"), (2599, "b"), (2600, nil)] as [(Double, String?)])
    func findsTheSegmentUnderThePlayhead(time: Double, expected: String?) throws {
        var plan = PlaybackPlan(request: PlaybackRequest(item: Item(id: "ep1", name: "n", type: .episode)),
                                mediaSource: MediaSource(id: "ms"), delivery: .directPlay, streamURL: URL(string: "http://x")!,
                                headers: [:], playSessionID: nil, sidecarSubtitles: [], audioStream: nil, subtitleStream: nil)
        plan.segments = try Self.segments().filter { $0.type != .other }
        #expect(plan.segment(at: time)?.id == expected)
    }
}
