import Foundation
import ServerKit

/// One reported Jellyfin playback session: `start` goes out first, `stop` last, and everything in
/// between is sent in order by a single drain task, so the server never sees a report out of sequence.
@MainActor
final class PlaybackReporter {
    private let send: AsyncStream<(PlaybackProgress.Kind, PlaybackProgress)>.Continuation
    private var heartbeat: Task<Void, Never>?

    init(client: JellyfinClient, start: PlaybackProgress) {
        let (stream, continuation) = AsyncStream<(PlaybackProgress.Kind, PlaybackProgress)>.makeStream()
        send = continuation
        Task {
            for await (kind, progress) in stream { try? await client.report(kind, progress) }
        }
        continuation.yield((.start, start))
    }

    /// Starts the 10 s progress heartbeat; `snapshot` is read on each beat.
    func beat(every interval: Duration = .seconds(10), _ snapshot: @escaping @MainActor () -> PlaybackProgress?) {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                if let progress = snapshot() { self?.progress(progress) }
            }
        }
    }

    func progress(_ progress: PlaybackProgress) {
        send.yield((.progress, progress))
    }

    func stop(_ progress: PlaybackProgress) {
        heartbeat?.cancel()
        send.yield((.stop, progress))
        send.finish()
    }
}
