import Foundation
import Synchronization
import Testing
@testable import PlayerKit
@testable import ServerKit

@MainActor
@Suite struct PlaybackReporterTests {
    /// What the server heard, in order; it answers nothing until `open`.
    final class Server: Sendable {
        let heard = Mutex<[String]>([])
        let gate = AsyncStream<Void>.makeStream()

        func open() { gate.continuation.finish() }

        func hear(_ kind: PlaybackProgress.Kind, _ progress: PlaybackProgress) async {
            for await _ in gate.stream {}
            heard.withLock { $0.append("\(kind) \(Int(Ticks.seconds(progress.positionTicks)))") }
        }
    }

    func state(_ position: TimeInterval, paused: Bool = false) -> PlaybackReporter.State {
        PlaybackReporter.State(position: position, isPaused: paused, audio: nil, subtitle: nil)
    }

    func reporter(_ server: Server) -> PlaybackReporter {
        PlaybackReporter(plan: EngineTracksTests.plan(.directPlay), after: nil, start: state(0), every: .seconds(1000),
                         send: { await server.hear($0, $1) }, beat: {})
    }

    @Test func aSlowServerHearsOnlyTheNewest() async {
        let server = Server()
        let reporter = reporter(server)
        for position in 1...50 { reporter.progress(state(Double(position) * 10)) }
        let done = reporter.stop(state(505))
        server.open()
        #expect(await done.value)
        let heard = server.heard.withLock { $0 }
        #expect(heard.first == "start 0" && heard.last == "stop 505" && heard.count <= 3)
    }

    @Test func aPausedPositionIsReportedOnce() {
        let reporter = reporter(Server())
        #expect(reporter.progress(state(600, paused: true)))
        #expect(!reporter.progress(state(600, paused: true)))
        #expect(reporter.progress(state(600)))
    }

    @Test func aSessionTheServerGaveUpOnIsNotStopped() async {
        let server = Server()
        server.open()
        let reporter = reporter(server)
        reporter.progress(state(2400, paused: true))
        _ = await reporter.stop(state(2400, paused: true), at: .now.addingTimeInterval(3600)).value
        #expect(!server.heard.withLock { $0 }.contains { $0.hasPrefix("stop") })
    }
}
