import Foundation
import ServerKit

/// One reported Jellyfin playback session: `start` goes out first, `stop` last, after the previous session's, and in
/// between only the newest state, so a slow server is never left a backlog to work through.
@MainActor
final class PlaybackReporter {
    /// Where playback stands at one report.
    struct State {
        let position: TimeInterval
        let isPaused: Bool
        let audio: MediaStream?
        let subtitle: MediaStream?

        /// Whether `other` would tell the server nothing new.
        func says(_ other: State) -> Bool {
            abs(position - other.position) < 0.5 && isPaused == other.isPaused && audio?.index == other.audio?.index
                && subtitle?.index == other.subtitle?.index
        }
    }

    typealias Send = @Sendable (PlaybackProgress.Kind, PlaybackProgress) async throws -> Void

    /// Reports waiting their turn, shared with the task that sends them.
    @MainActor private final class Outbox {
        var waiting: [(PlaybackProgress.Kind, PlaybackProgress)] = []

        func add(_ kind: PlaybackProgress.Kind, _ progress: PlaybackProgress) {
            if waiting.last?.0 == .progress { waiting.removeLast() }
            waiting.append((kind, progress))
        }

        func next() -> (PlaybackProgress.Kind, PlaybackProgress)? { waiting.isEmpty ? nil : waiting.removeFirst() }
    }

    /// Jellyfin ends a session itself after this long without a report.
    static let serverPatience: TimeInterval = 300

    private let plan: PlaybackPlan
    private let outbox = Outbox()
    private let wake: AsyncStream<Void>.Continuation
    private let drain: Task<Bool, Never>
    private var heartbeat: Task<Void, Never>?
    private var last: (state: State, at: Date)

    /// Reports `start` once `previous` has drained. Every `interval` until stopped it then calls `beat`, for a progress
    /// report or, while nothing changes, whatever keeps the session's transcode alive.
    init(plan: PlaybackPlan, after previous: Task<Bool, Never>?, start: State, every interval: Duration = .seconds(10),
         send: @escaping Send, beat: @escaping @MainActor () -> Void) {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.plan = plan
        wake = continuation
        last = (start, .now)
        drain = Task { [outbox] in
            _ = await previous?.value
            var delivered = false
            for await _ in stream {
                while let (kind, progress) = outbox.next() { delivered = (try? await send(kind, progress)) != nil }
            }
            return delivered
        }
        outbox.add(.start, report(start))
        wake.yield()
        heartbeat = Task {
            while true {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                beat()
            }
        }
    }

    deinit {
        heartbeat?.cancel()
        wake.finish()
    }

    /// Whether `state` differs from what the server heard last.
    func isNews(_ state: State) -> Bool { !last.state.says(state) }

    /// Reports `state`, unless it is what the server heard last: repeating a paused position would keep overwriting
    /// one made meanwhile on another device. False when there was nothing to say.
    @discardableResult
    func progress(_ state: State) -> Bool {
        guard isNews(state) else { return false }
        last = (state, .now)
        outbox.add(.progress, report(state))
        wake.yield()
        return true
    }

    /// Sends `stop` last; the returned task finishes once every report is sent, true if the server got the last one.
    /// A session left paused until the server gave up on it is over already, and stopping it would only put its old
    /// position back.
    func stop(_ state: State, at now: Date = .now) -> Task<Bool, Never> {
        heartbeat?.cancel()
        if isNews(state) || now.timeIntervalSince(last.at) < Self.serverPatience {
            outbox.add(.stop, report(state))
            wake.yield()
        }
        wake.finish()
        return drain
    }

    private func report(_ state: State) -> PlaybackProgress {
        PlaybackProgress(plan: plan, position: state.position, isPaused: state.isPaused,
                         audioStreamIndex: state.audio?.index, subtitleStreamIndex: state.subtitle?.index)
    }
}
