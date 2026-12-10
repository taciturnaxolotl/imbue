import Foundation
import ServerKit

/// One reported Jellyfin playback session: `start` goes out first, `stop` last, and everything in
/// between is sent in order by a single drain task, after the previous session's, so the server never
/// sees a report out of sequence.
@MainActor
final class PlaybackReporter {
    /// Where playback stands at one report.
    struct State {
        let position: TimeInterval
        let isPaused: Bool
        let audio: MediaStream?
        let subtitle: MediaStream?
    }

    private let plan: PlaybackPlan
    private let send: AsyncStream<(PlaybackProgress.Kind, PlaybackProgress)>.Continuation
    private let drain: Task<Void, Never>
    private var heartbeat: Task<Void, Never>?

    /// Reports `start` once `previous` has drained, then `read()` every `interval` until stopped or nil.
    init(client: JellyfinClient, plan: PlaybackPlan, after previous: Task<Void, Never>?, start: State,
         every interval: Duration = .seconds(10), read: @escaping @MainActor () -> State?) {
        let (stream, continuation) = AsyncStream<(PlaybackProgress.Kind, PlaybackProgress)>.makeStream()
        self.plan = plan
        send = continuation
        drain = Task {
            await previous?.value
            for await (kind, progress) in stream { try? await client.report(kind, progress) }
        }
        continuation.yield((.start, report(start)))
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let state = read() else { return }
                self?.progress(state)
            }
        }
    }

    func progress(_ state: State) {
        send.yield((.progress, report(state)))
    }

    /// Sends `stop` last; the returned task finishes once the server has every report.
    func stop(_ state: State) -> Task<Void, Never> {
        heartbeat?.cancel()
        send.yield((.stop, report(state)))
        send.finish()
        return drain
    }

    private func report(_ state: State) -> PlaybackProgress {
        PlaybackProgress(plan: plan, position: state.position, isPaused: state.isPaused,
                         audioStreamIndex: state.audio?.index, subtitleStreamIndex: state.subtitle?.index)
    }
}
