import AetherEngine
import Combine
import Foundation
import ServerKit
#if canImport(UIKit)
import UIKit
#endif

/// The app's one engine, and the bridge between Jellyfin and it: negotiates a plan, picks load options,
/// maps Jellyfin stream indices onto engine tracks, and reports progress back to the server.
@MainActor
@Observable
public final class Player {
    /// The server and settings one play was asked with, kept for its renegotiations.
    private struct Context {
        let client: JellyfinClient
        let settings: PlayerSettings
    }

    /// One plan in the engine, the tracks playing from it, and its reports once it has loaded.
    private struct Session {
        let plan: PlaybackPlan
        let context: Context
        var audio: MediaStream?
        var subtitle: MediaStream?
        var reporter: PlaybackReporter?
    }

    private enum Phase {
        case idle
        /// Asking the server for a plan, behind the player's spinner.
        case negotiating(Item, Context)
        /// The plan is in the engine, loading or loaded.
        case playing(Session)
    }

    public let engine: AetherEngine
    private var phase = Phase.idle
    /// Why the last playback ended early, until dismissed.
    public private(set) var error: String?
    /// Called once the server has the last report of a session that ended, so watch state can be refetched.
    @ObservationIgnored public var onSessionEnded: (@MainActor () -> Void)?

    /// The load in flight, nil once it lands: a first play, a renegotiation or a foreground restore. Each replaces the last.
    @ObservationIgnored private var load: Task<Void, Never>?
    /// The last ended session's reports, which the next session's wait behind.
    @ObservationIgnored private var lastReports: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    private var session: Session? {
        if case .playing(let session) = phase { session } else { nil }
    }

    public var plan: PlaybackPlan? { session?.plan }
    public var audioStream: MediaStream? { session?.audio }
    public var subtitleStream: MediaStream? { session?.subtitle }

    /// What is playing or about to, from the moment it is asked for.
    public var item: Item? {
        switch phase {
        case .idle: nil
        case .negotiating(let item, _): item
        case .playing(let session): session.plan.item
        }
    }

    public var isActive: Bool { item != nil }

    public init() throws {
        engine = try AetherEngine()
        engine.deactivatesAudioSessionOnStop = true
        // AVKit owns Now Playing on the native route; the engine owns it on the software route.
        engine.ownsSoftwareNowPlaying = true
        // No subtitle offset control, so no read-ahead: on Matroska that reader downloads the video a second time.
        engine.maximumSubtitleAdvanceSeconds = 0

        // `$state` publishes in willSet, so the new state is passed along rather than re-read, and anything
        // that drives the engine waits until the assignment is done. An end only counts once a load has landed;
        // during one, a failure arrives as the load's error, and a replaced load's end is stale.
        engine.$state.removeDuplicates().sink { [weak self] state in
            switch state {
            case .playing, .paused: self?.reportProgress(isPaused: state == .paused)
            case .ended, .error:
                Task { @MainActor [weak self] in
                    guard let self, plan != nil, self.load == nil else { return }
                    if case .error(let message) = state { fail(message) } else { stop() }
                }
            default: break
            }
        }.store(in: &subscriptions)

        engine.seekEvents.sink { [weak self] event in
            if case .landed = event.outcome { self?.reportProgress() }
        }.store(in: &subscriptions)

        #if canImport(UIKit)
        // A paused video the background policy released comes back paused, ready to play, rather than
        // leaving AVKit on an item the engine no longer feeds.
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.restoreAfterBackground() }
            .store(in: &subscriptions)
        #endif

        // Picks made in AVKit's own menus land here too, so the engine's selection is the one to follow.
        engine.$activeAudioTrackIndex.removeDuplicates().sink { [weak self] id in
            guard let self, let id, let stream = plan?.stream(.audio, engineID: id) else { return }
            update { $0.audio = stream }
            reportProgress()
        }.store(in: &subscriptions)
        engine.$activeSubtitleTrackIndex.removeDuplicates().dropFirst().sink { [weak self] id in
            guard let self, let plan, subtitleStream.flatMap(plan.route) != .renegotiate else { return }
            update { $0.subtitle = id.flatMap { plan.stream(.subtitle, engineID: $0) } }
            reportProgress()
        }.store(in: &subscriptions)
    }

    /// Ends whatever played, then negotiates a plan for the item and starts it. Playback resumes from the
    /// item's own resume point (PlaybackInfo carries none) unless `position` overrides it; 0 starts over.
    public func play(_ item: Item, from position: TimeInterval? = nil, client: JellyfinClient, settings: PlayerSettings) {
        EngineLog.emit("[imbue] play requested: \(item.name)", category: .engine)
        stop()
        error = nil
        let context = Context(client: client, settings: settings)
        phase = .negotiating(item, context)
        run {
            let request = PlaybackRequest(item: item, startPosition: position)
            try await self.start(client.playbackPlan(request, quality: settings.streamingQuality), context)
        }
    }

    public func select(audio stream: MediaStream) {
        guard let plan else { return }
        if case .transcode = plan.delivery { return renegotiate(audio: stream, subtitle: subtitleStream) }
        guard let id = plan.engineTrackID(for: stream) else { return }
        engine.selectAudioTrack(index: id)
    }

    public func select(subtitle stream: MediaStream?) {
        guard let plan else { return }
        // Changing to or from a subtitle only the server can deliver means a new transcode.
        if [stream, subtitleStream].contains(where: { $0.flatMap(plan.route) == .renegotiate }) {
            return renegotiate(audio: audioStream, subtitle: stream)
        }
        if let stream {
            guard let id = plan.engineTrackID(for: stream) else { return }
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
    }

    public func skip(by seconds: Double) {
        let target = max(0, engine.clock.currentTime + seconds)
        Task { await engine.seek(to: target) }
    }

    /// Ends playback, including one still negotiating, telling the server where the viewer stopped.
    /// The returned task finishes once the server has every report.
    @discardableResult
    public func stop() -> Task<Void, Never>? {
        load?.cancel()
        load = nil
        endReporting()
        phase = .idle
        engine.stop()
        return lastReports
    }

    public func dismissError() {
        error = nil
    }

    /// Asks the server for a new transcode with these tracks, picking up where playback is now.
    private func renegotiate(audio: MediaStream?, subtitle: MediaStream?) {
        guard let plan, let context = session?.context else { return }
        let position = engine.clock.currentTime
        let subtitle: SubtitleChoice = subtitle.map { .stream($0.index) } ?? .off
        run {
            try await self.start(context.client.renegotiate(plan, at: position, audio: audio?.index, subtitle: subtitle), context)
        }
    }

    private func restoreAfterBackground() {
        guard plan != nil, load == nil, engine.needsForegroundVideoRestore else { return }
        run { try await self.engine.reloadAtCurrentPosition { $0.autoplay = false } }
    }

    /// Runs `work` as the one load, replacing any in flight.
    /// A failure ends playback; a cancellation means something newer took over.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        load?.cancel()
        load = Task {
            do {
                try await work()
                if !Task.isCancelled { load = nil }
            } catch {
                guard !Task.isCancelled else { return }
                load = nil
                guard !(error is CancellationError) else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func start(_ plan: PlaybackPlan, _ context: Context) async throws {
        try Task.checkCancellation()
        let sameItem = self.plan?.item.id == plan.item.id
        endReporting()
        phase = .playing(Session(plan: plan, context: context, audio: plan.audioStream, subtitle: plan.subtitleStream))
        // A renegotiation keeps the item, and with it the Now Playing identity already staged.
        if !sameItem { stageNowPlaying(plan.item, client: context.client) }

        EngineLog.emit("[imbue] loading \(plan.delivery) at \(plan.startPosition ?? 0)s", category: .engine)
        try await engine.load(
            url: plan.streamURL,
            startPosition: plan.startPosition,
            options: options(for: plan, settings: context.settings),
            audioSourceStreamIndex: plan.audioStream.flatMap(plan.engineTrackID).map(Int32.init)
        )
        try Task.checkCancellation()
        // Each load starts with the renditions deselected; AVKit draws whichever subtitle the engine has on.
        engine.setNativeSubtitleRendering(true)
        let reporter = PlaybackReporter(client: context.client, plan: plan, after: lastReports, start: state()) { [weak self] in self?.state() }
        update { $0.reporter = reporter }
    }

    private func update(_ change: (inout Session) -> Void) {
        guard case .playing(var session) = phase else { return }
        change(&session)
        phase = .playing(session)
    }

    /// The one way playback ends early: stops everything and keeps the reason for the viewer.
    private func fail(_ message: String) {
        guard isActive else { return }
        EngineLog.emit("[imbue] playback failed: \(message)", category: .engine)
        stop()
        error = message
    }

    private func stageNowPlaying(_ item: Item, client: JellyfinClient) {
        engine.setNowPlayingInfo(NowPlaying.info(for: item))
        engine.setExternalMetadata(NowPlaying.metadata(for: item, artwork: nil))
        Task { [weak self] in
            let artwork = await NowPlaying.artwork(for: item, from: client)
            guard let self, artwork != nil, self.plan?.item.id == item.id else { return }
            engine.setExternalMetadata(NowPlaying.metadata(for: item, artwork: artwork))
        }
    }

    /// Ends the reported session, if one is running, and calls `onSessionEnded` once the server has its last report.
    private func endReporting() {
        guard let reporter = session?.reporter else { return }
        update { $0.reporter = nil }
        let drain = reporter.stop(state())
        lastReports = drain
        Task { [weak self] in
            await drain.value
            self?.onSessionEnded?()
        }
    }

    private func reportProgress(isPaused: Bool? = nil) {
        session?.reporter?.progress(state(isPaused: isPaused))
    }

    private func state(isPaused: Bool? = nil) -> PlaybackReporter.State {
        PlaybackReporter.State(position: engine.clock.currentTime, isPaused: isPaused ?? (engine.state != .playing),
                               audio: audioStream, subtitle: subtitleStream)
    }

    private func options(for plan: PlaybackPlan, settings: PlayerSettings) -> LoadOptions {
        var options = LoadOptions()
        options.httpHeaders = plan.headers
        options.audioBridgeMode = settings.losslessAudio ? .lossless : .surroundCompat
        options.dolbyVisionHandling = settings.convertDolbyVisionProfile7 ? .automatic : .baseLayerOnlyForProfile7
        options.prepareNativeSubtitles = true
        options.nativeAudioTrackMenu = true
        options.serveIFramePlaylist = true
        options.skipsContainerAttachments = true
        options.forwardBufferSegments = 30
        options.externalSubtitles = plan.sidecarSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.name, language: $0.language, httpHeaders: plan.headers)
        }
        options.initialSubtitleTrackID = plan.subtitleStream.flatMap(plan.engineTrackID)
        // A cold server transcode can take most of a minute to produce its first segment.
        if case .transcode = plan.delivery {
            // Straight to AVPlayer: the engine's carriage probe fetches the transcode's first segment, which
            // makes Jellyfin start ffmpeg at the beginning only to restart it at the resume point.
            options.nativeRemoteHLS = true
            options.nativeRemoteHLSReadinessBudgetSeconds = 90
        }
        #if os(tvOS)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        options.matchContentEnabled = window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
        #endif
        return options
    }
}
