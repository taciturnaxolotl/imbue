import AetherEngine
import Combine
import Foundation
import MediaPlayer
import ServerKit

/// The app's one engine, and the bridge between a Jellyfin `PlaybackPlan` and it: picks load options,
/// maps Jellyfin stream indices onto engine tracks, and reports progress back to the server.
@MainActor
@Observable
public final class Player {
    public let engine: AetherEngine
    public private(set) var plan: PlaybackPlan?
    public private(set) var audioStream: MediaStream?
    public private(set) var subtitleStream: MediaStream?

    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    public init() throws {
        EngineLogFile.install()
        engine = try AetherEngine()
        engine.nativeAudioSessionActivationEnabled = true
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true

        engine.$state.removeDuplicates().dropFirst().sink { [weak self] state in
            switch state {
            case .playing, .paused: self?.report(.progress)
            case .ended: self?.finish()
            default: break
            }
        }.store(in: &subscriptions)

        engine.seekEvents.sink { [weak self] event in
            if case .landed = event.outcome { self?.report(.progress) }
        }.store(in: &subscriptions)
    }

    /// Loads and starts the plan. Throws the engine's load error; a `CancellationError` means a newer load replaced this one.
    public func play(_ plan: PlaybackPlan, reportingTo client: JellyfinClient, settings: PlayerSettings) async throws {
        finish()
        self.plan = plan
        self.client = client
        audioStream = plan.defaultAudioStream
        subtitleStream = plan.defaultSubtitleStream

        engine.setNowPlayingInfo(Self.nowPlayingInfo(for: plan.item))
        try await engine.load(
            url: plan.streamURL,
            startPosition: plan.startPosition,
            options: options(for: plan, settings: settings),
            audioSourceStreamIndex: audioStream.flatMap { plan.engineTrackID(for: $0) }.map(Int32.init)
        )

        report(.start)
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.report(.progress)
            }
        }
    }

    public func select(audio stream: MediaStream) {
        guard let plan, let id = plan.engineTrackID(for: stream) else { return }
        audioStream = stream
        engine.selectAudioTrack(index: id)
        report(.progress)
    }

    public func select(subtitle stream: MediaStream?) {
        subtitleStream = stream
        if let stream, let id = plan?.engineTrackID(for: stream) {
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
        report(.progress)
    }

    /// Ends the session, telling the server where the viewer stopped.
    public func stop() {
        finish()
        engine.stop()
    }

    private func finish() {
        heartbeat?.cancel()
        heartbeat = nil
        report(.stop)
        plan = nil
        client = nil
    }

    private func report(_ kind: PlaybackProgress.Kind) {
        guard let plan, let client else { return }
        let progress = PlaybackProgress(plan: plan, position: engine.clock.currentTime, isPaused: engine.state != .playing,
                                        audioStreamIndex: audioStream?.index, subtitleStreamIndex: subtitleStream?.index)
        Task { try? await client.report(kind, progress) }
    }

    private func options(for plan: PlaybackPlan, settings: PlayerSettings) -> LoadOptions {
        var options = LoadOptions()
        options.httpHeaders = plan.headers
        options.audioBridgeMode = settings.losslessAudio ? .lossless : .surroundCompat
        options.dolbyVisionHandling = settings.convertDolbyVisionProfile7 ? .automatic : .baseLayerOnlyForProfile7
        options.confirmAtmos = true
        options.prepareNativeSubtitles = true
        options.externalSubtitles = plan.sidecarSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.name, language: $0.language, httpHeaders: plan.headers)
        }
        options.initialSubtitleTrackID = subtitleStream.flatMap { plan.engineTrackID(for: $0) }
        return options
    }

    private static func nowPlayingInfo(for item: Item) -> [String: Any] {
        var info: [String: Any] = [MPMediaItemPropertyTitle: item.name]
        if let series = item.seriesName {
            info[MPMediaItemPropertyArtist] = [series, item.episodeLabel].compactMap { $0 }.joined(separator: " · ")
        }
        return info
    }
}

extension PlaybackPlan {
    /// The engine's id for a Jellyfin stream: the container index for embedded streams, the
    /// registered sidecar id for external ones.
    @MainActor func engineTrackID(for stream: MediaStream) -> Int? {
        if let ordinal = sidecarSubtitles.firstIndex(where: { $0.streamIndex == stream.index }) {
            return AetherEngine.externalSubtitleTrackIDBase + ordinal
        }
        return containerIndex(of: stream.index)
    }
}
