import AetherEngine
import Combine
import AVFoundation
import Foundation
import MediaPlayer
import ServerKit
#if os(tvOS)
import AVKit
import UIKit
#endif

/// The app's one engine, and the bridge between a Jellyfin `PlaybackPlan` and it: picks load options,
/// maps Jellyfin stream indices onto engine tracks, and reports progress back to the server.
@MainActor
@Observable
public final class Player {
    public let engine: AetherEngine
    public private(set) var plan: PlaybackPlan?
    public private(set) var audioStream: MediaStream?
    public private(set) var subtitleStream: MediaStream?

    @ObservationIgnored private var reporter: PlaybackReporter?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    public init() throws {
        EngineLogFile.install()
        engine = try AetherEngine()
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        engine.ownsSoftwareNowPlaying = true
        // No subtitle offset control, so no read-ahead: on Matroska that reader downloads the video a second time.
        engine.maximumSubtitleAdvanceSeconds = 0

        // `$state` publishes in willSet, so the new state is passed along rather than re-read.
        engine.$state.removeDuplicates().sink { [weak self] state in
            switch state {
            case .playing, .paused: self?.reportProgress(isPaused: state == .paused)
            case .ended: self?.stop()
            default: break
            }
        }.store(in: &subscriptions)

        engine.seekEvents.sink { [weak self] event in
            if case .landed = event.outcome { self?.reportProgress() }
        }.store(in: &subscriptions)
    }

    /// Loads and starts the plan. Throws the engine's load error; a `CancellationError` means a newer load replaced this one.
    public func play(_ plan: PlaybackPlan, reportingTo client: JellyfinClient, settings: PlayerSettings) async throws {
        endReporting()
        self.plan = plan
        audioStream = plan.defaultAudioStream
        subtitleStream = plan.defaultSubtitleStream

        engine.setNowPlayingInfo(Self.nowPlayingInfo(for: plan.item))
        try await engine.load(
            url: plan.streamURL,
            startPosition: plan.startPosition,
            options: options(for: plan, settings: settings),
            audioSourceStreamIndex: audioStream.flatMap { plan.engineTrackID(for: $0) }.map(Int32.init)
        )
        guard self.plan?.item.id == plan.item.id, reporter == nil else { return }

        let reporter = PlaybackReporter(client: client, start: snapshot())
        reporter.beat { [weak self] in self?.snapshot() }
        self.reporter = reporter
    }

    public func select(audio stream: MediaStream) {
        guard let id = plan?.engineTrackID(for: stream) else { return }
        audioStream = stream
        engine.selectAudioTrack(index: id)
        reportProgress()
    }

    public func select(subtitle stream: MediaStream?) {
        if let stream {
            guard let id = plan?.engineTrackID(for: stream) else { return }
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
        subtitleStream = stream
        reportProgress()
    }

    public func skip(by seconds: Double) {
        let target = max(0, engine.clock.currentTime + seconds)
        Task { await engine.seek(to: target) }
    }

    /// Ends the session, telling the server where the viewer stopped.
    public func stop() {
        endReporting()
        plan = nil
        engine.stop()
    }

    private func endReporting() {
        if let reporter { reporter.stop(snapshot()) }
        reporter = nil
    }

    private func reportProgress(isPaused: Bool? = nil) {
        reporter?.progress(snapshot(isPaused: isPaused))
    }

    private func snapshot(isPaused: Bool? = nil) -> PlaybackProgress {
        PlaybackProgress(plan: plan!, position: engine.clock.currentTime, isPaused: isPaused ?? (engine.state != .playing),
                         audioStreamIndex: audioStream?.index, subtitleStreamIndex: subtitleStream?.index)
    }

    private func options(for plan: PlaybackPlan, settings: PlayerSettings) -> LoadOptions {
        var options = LoadOptions()
        options.httpHeaders = plan.headers
        options.audioBridgeMode = settings.losslessAudio ? .lossless : .surroundCompat
        options.dolbyVisionHandling = settings.convertDolbyVisionProfile7 ? .automatic : .baseLayerOnlyForProfile7
        options.prepareNativeSubtitles = true
        options.skipsContainerAttachments = true
        options.forwardBufferSegments = 30
        options.externalSubtitles = plan.sidecarSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.name, language: $0.language, httpHeaders: plan.headers)
        }
        options.initialSubtitleTrackID = subtitleStream.flatMap { plan.engineTrackID(for: $0) }
        #if os(tvOS)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        options.matchContentEnabled = window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
        #endif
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
