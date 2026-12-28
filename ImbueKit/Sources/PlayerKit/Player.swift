import AetherEngine
import Combine
import Foundation
import ServerKit
#if canImport(UIKit)
import UIKit
#endif

/// A session as it ends, before the server has heard of it.
public struct EndedSession: Sendable {
    public let item: Item
    public let client: JellyfinClient
    public let position: TimeInterval
    /// Finishes once the last report is sent: whether the server got it, false when it was unreachable.
    public let reported: Task<Bool, Never>
}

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
    /// The skippable segment under the playhead, if any.
    public private(set) var skippableSegment: MediaSegment?
    /// Where a video released in the background was put back, until it plays again.
    public private(set) var restoredPosition: TimeInterval?
    #if os(tvOS)
    /// AVKit can't list or switch the tracks: a server stream, or a direct play whose HDR master the TV refused.
    public private(set) var tracksAreOurs = false
    #endif
    /// Called whenever there is something new to report, for keeping the spot on this device too.
    @ObservationIgnored public var onProgress: (@MainActor (Item, TimeInterval, JellyfinClient) -> Void)?
    @ObservationIgnored public var onSessionEnded: (@MainActor (EndedSession) -> Void)?
    /// Takes the place of stopping when an item whose credits were skipped reaches its end.
    @ObservationIgnored public var onCreditsSkipped: (@MainActor () -> Void)?
    /// The credits were skipped and the viewer hasn't gone back since.
    @ObservationIgnored public private(set) var creditsSkipped = false {
        didSet { if !creditsSkipped { finishedAt = nil } }
    }
    /// The item's end, once skipped to: where its session ends, wherever the picture stands by then.
    @ObservationIgnored private var finishedAt: TimeInterval?

    /// The load in flight, nil once it lands: a first play, a renegotiation or a foreground restore. Each replaces the last.
    @ObservationIgnored private var load: Task<Void, Never>?
    /// The last ended session's reports, which the next session's wait behind.
    @ObservationIgnored private var lastReports: Task<Bool, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    /// The clock's last reading, to tell entering a segment forwards from seeking back into it.
    @ObservationIgnored private var playhead: TimeInterval = 0
    /// The last position known to be right, for while a load has the engine's clock at zero.
    @ObservationIgnored private var lastPosition: TimeInterval?
    /// Paused last, rather than played, whatever load or seek the engine is busy with since.
    @ObservationIgnored private var isPaused = false
    /// The segments of this item automatic skipping has had its one go at.
    @ObservationIgnored private var autoSkipped: Set<MediaSegment.ID> = []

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
        engine.ownsSoftwareNowPlaying = true
        #if os(iOS)
        // iOS shows every route in our own player on the bare layer, so nothing from AVKit activates audio or owns Now Playing.
        engine.nativeAudioSessionActivationEnabled = true
        engine.ownsVideoNowPlayingSession = true
        engine.ownsVideoNowPlayingCommands = true
        #endif
        // No subtitle offset control, so no read-ahead: on Matroska that reader downloads the video a second time.
        engine.maximumSubtitleAdvanceSeconds = 0

        // `$state` publishes in willSet, so the new state is passed along rather than re-read, and anything
        // that drives the engine waits until the assignment is done. An end only counts once a load has landed;
        // during one, a failure arrives as the load's error, and a replaced load's end is stale.
        engine.$hasFirstFrameReadyForDisplay.removeDuplicates().filter { $0 }.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.pendingSeek = nil }
        }.store(in: &subscriptions)
        engine.$state.removeDuplicates().sink { [weak self] state in
            if state == .playing { self?.restoredPosition = nil }
            if [.playing, .paused].contains(state) { self?.isPaused = state == .paused }
            switch state {
            case .playing, .paused: self?.reportProgress(isPaused: state == .paused)
            case .ended, .error:
                Task { @MainActor [weak self] in
                    guard let self, self.load == nil else { return }
                    settle(state)
                }
            default: break
            }
        }.store(in: &subscriptions)

        // The clock ticks at ~10 Hz while playing and on every seek, and the segment only changes on entering or leaving one.
        engine.clock.$currentTime.sink { [weak self] time in self?.follow(time) }.store(in: &subscriptions)

        engine.seekEvents.sink { [weak self] event in
            if case .landed = event.outcome { self?.reportProgress() }
        }.store(in: &subscriptions)

        #if os(tvOS)
        engine.$videoRoute.combineLatest(engine.$currentAVPlayer, engine.$nativeSubtitleRenditionsServed)
            .map { route, player, served in route == .remoteBypass || (route == .loopback && player != nil && !served) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ours in
                guard let self else { return }
                tracksAreOurs = ours
                EngineLog.emit("[imbue] track menus are \(ours ? "ours" : "AVKit's")", category: .engine)
                // Both ways, since a reload passes through having no tracks on its way to having them.
                if engine.videoRoute == .loopback { engine.setNativeSubtitleRendering(!ours) }
            }.store(in: &subscriptions)
        #endif

        #if canImport(UIKit)
        // A paused video the background policy released comes back paused, ready to play, rather than
        // leaving AVKit on an item the engine no longer feeds. Runs on didBecomeActive (after AetherEngine's
        // own observer clears isBackgrounded) so the restore isn't torn back down as a background load.
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.restoreAfterBackground() }
            }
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
            // A load clears the selection before restoring it, as does being released in the background.
            guard id != nil || (load == nil && !engine.needsForegroundVideoRestore) else { return }
            update { $0.subtitle = id.flatMap { plan.stream(.subtitle, engineID: $0) } }
            reportProgress()
        }.store(in: &subscriptions)
    }

    /// Ends whatever played, then negotiates a plan for the item and starts it. Playback resumes from the
    /// item's own resume point (PlaybackInfo carries none) unless `position` overrides it; 0 starts over.
    public func play(_ item: Item, from position: TimeInterval? = nil, client: JellyfinClient, settings: PlayerSettings) {
        begin(item, from: position ?? item.userData?.resumePosition, client: client, settings: settings) {
            try await client.playbackPlan(PlaybackRequest(item: item, startPosition: position), quality: settings.streamingQuality)
        }
    }

    /// Plays a plan made without asking the server, such as a downloaded file's. It reports like any other.
    public func play(_ plan: PlaybackPlan, client: JellyfinClient, settings: PlayerSettings) {
        begin(plan.item, from: plan.startPosition, client: client, settings: settings) { plan }
    }

    private func begin(_ item: Item, from position: TimeInterval?, client: JellyfinClient, settings: PlayerSettings,
                       plan: @escaping @MainActor () async throws -> PlaybackPlan) {
        EngineLog.emit("[imbue] play requested: \(item.name)", category: .engine)
        stop()
        error = nil
        playhead = 0
        lastPosition = position
        isPaused = false
        autoSkipped = []
        creditsSkipped = false
        pendingSeek = nil
        let context = Context(client: client, settings: settings)
        phase = .negotiating(item, context)
        run { try await self.start(plan(), context) }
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
            update { $0.subtitle = nil }
        }
    }

    /// A seek asked for before the first frame, which the timeline shows until playback gets there.
    public private(set) var pendingSeek: TimeInterval?

    /// Where playback stands, or is about to: any load, the engine's own included, zeroes its clock until the first frame.
    public var position: TimeInterval {
        engine.hasFirstFrameReadyForDisplay ? engine.clock.currentTime : pendingSeek ?? lastPosition ?? 0
    }

    /// Seeks, at any point: the engine keeps a seek made while it loads, and one made before the server
    /// answered is applied once the load lands.
    public func seek(to target: TimeInterval) async {
        // Going back into the item after skipping its credits means it is still being watched.
        creditsSkipped = false
        guard !engine.hasFirstFrameReadyForDisplay else { return await engine.seek(to: target) }
        pendingSeek = target
        if case .playing = phase { await engine.seek(to: target) }
    }

    public func skip(by seconds: Double) {
        let target = max(0, position + seconds)
        Task { await seek(to: target) }
    }

    /// Seeks to the end of the segment under the playhead, or with `toEnd` past everything after it too.
    public func skipSegment(toEnd: Bool = false) {
        guard let segment = skippableSegment else { return }
        let end = engine.duration > 0 ? engine.duration : segment.end
        if segment.type == .outro {
            creditsSkipped = true
            // Nothing left to see. Seeking there instead parks a paused video on its last frame.
            if session?.reporter != nil, toEnd || segment.end >= end - 1 {
                finishedAt = end
                return finish()
            }
        }
        let target = toEnd ? end : min(segment.end, end)
        Task { await engine.seek(to: target) }
    }

    /// The item reached its end.
    private func finish() {
        if creditsSkipped, let onCreditsSkipped { onCreditsSkipped() } else { stop() }
    }

    /// Acts on an engine that ended or failed; one that did so during a load is asked again once the load is over.
    private func settle(_ state: PlaybackState) {
        guard plan != nil else { return }
        switch state {
        case .ended: finish()
        case .error(let message): fail(message)
        default: break
        }
    }

    /// Ends playback, including one still negotiating, telling the server where the viewer stopped.
    /// The returned task finishes once every report is sent, true if the server got the last.
    @discardableResult
    public func stop() -> Task<Bool, Never>? {
        load?.cancel()
        load = nil
        endReporting()
        phase = .idle
        skippableSegment = nil
        restoredPosition = nil
        engine.stop()
        return lastReports
    }

    public func dismissError() {
        error = nil
    }

    /// Asks the server for a new transcode with these tracks, picking up where playback is now.
    private func renegotiate(audio: MediaStream?, subtitle: MediaStream?) {
        guard let plan, let context = session?.context else { return }
        let subtitle: SubtitleChoice = subtitle.map { .stream($0.index) } ?? .off
        run {
            let next: PlaybackPlan
            do {
                next = try await context.client.renegotiate(plan, at: self.position, audio: audio?.index, subtitle: subtitle)
            } catch {
                // What was playing still is, with the tracks it had, unless this replaced a load that never finished.
                if self.engine.state == .idle { throw error }
                EngineLog.emit("[imbue] track change refused: \(error.localizedDescription)", category: .engine)
                return
            }
            try await self.start(next, context, paused: self.isPaused)
        }
    }

    private func restoreAfterBackground() {
        guard plan != nil, load == nil, engine.needsForegroundVideoRestore else { return }
        restoredPosition = position
        EngineLog.emit("[imbue] restoring at \(Int(position))s", category: .engine)
        run {
            // The network can take a moment to come back after sleep.
            for (attempt, delay) in [2, 5, 10, 0].enumerated() {
                do {
                    if attempt == 0 {
                        _ = try await self.engine.reloadAtCurrentPosition { $0.autoplay = false }
                    } else {
                        // A failed reload leaves the engine without its place or tracks, so these go by ours.
                        guard let session = self.session else { return }
                        try await self.open(session.plan, session.context, audio: session.audio, subtitle: session.subtitle,
                                            at: self.position, paused: true)
                    }
                    return try await self.loaded()
                } catch {
                    try Task.checkCancellation()
                    guard delay > 0 else { throw error }
                    EngineLog.emit("[imbue] restore failed, trying again: \(error.localizedDescription)", category: .engine)
                    try await Task.sleep(for: .seconds(delay))
                }
            }
        }
    }

    private struct LoadFailure: LocalizedError {
        let errorDescription: String?
    }

    /// Waits out a load that goes on after the engine's call returns, as a server stream's does, and throws if it fails.
    private func loaded() async throws {
        while engine.state == .loading { try await Task.sleep(for: .milliseconds(200)) }
        if case .error(let message) = engine.state { throw LoadFailure(errorDescription: message) }
    }

    /// Runs `work` as the one load, replacing any in flight.
    /// A failure ends playback; a cancellation means something newer took over.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        load?.cancel()
        load = Task {
            do {
                try await work()
                guard !Task.isCancelled else { return }
                load = nil
                settle(engine.state)
            } catch {
                guard !Task.isCancelled else { return }
                load = nil
                guard !(error is CancellationError) else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func start(_ plan: PlaybackPlan, _ context: Context, paused: Bool = false) async throws {
        try Task.checkCancellation()
        let sameItem = self.plan?.item.id == plan.item.id
        // A renegotiation's video played on while the server answered, and either may have been sought meanwhile.
        let start = pendingSeek ?? (sameItem ? position : plan.startPosition)
        endReporting()
        lastPosition = start
        phase = .playing(Session(plan: plan, context: context, audio: plan.audioStream, subtitle: plan.subtitleStream))
        // A renegotiation keeps the item, and with it the Now Playing identity already staged.
        if !sameItem { stageNowPlaying(plan.item, client: context.client) }

        let segments = plan.segments.map { "\($0.type.rawValue) \(Int($0.start))-\(Int($0.end))s" }
        EngineLog.emit("[imbue] loading \(plan.delivery) at \(start ?? 0)s, segments \(segments)", category: .engine)
        // Holds the old picture across a renegotiation instead of flashing black.
        if sameItem { engine.prepareForItemReplacement() }
        try await open(plan, context, audio: plan.audioStream, subtitle: plan.subtitleStream, at: start, paused: paused)
        try Task.checkCancellation()
        let client = context.client
        let reporter = PlaybackReporter(plan: plan, after: lastReports, start: state()) { try await client.report($0, $1) } beat: { [weak self] in
            self?.beat()
        }
        update { $0.reporter = reporter }
    }

    private func open(_ plan: PlaybackPlan, _ context: Context, audio: MediaStream?, subtitle: MediaStream?,
                      at position: TimeInterval?, paused: Bool) async throws {
        let subtitleID = subtitle.flatMap(plan.engineTrackID)
        var options = options(for: plan, settings: context.settings)
        options.initialSubtitleTrackID = subtitleID
        options.autoplay = !paused
        try await engine.load(url: plan.streamURL, startPosition: position, options: options,
                              audioSourceStreamIndex: audio.flatMap(plan.engineTrackID).map(Int32.init))
        try Task.checkCancellation()
        // The engine doesn't apply `initialSubtitleTrackID` on this route.
        if engine.videoRoute == .remoteBypass, engine.activeSubtitleTrackIndex == nil, let subtitleID {
            engine.selectSubtitleTrack(index: subtitleID)
        }
        #if os(tvOS)
        // AVKit draws the subtitle on tvOS's native player; on remoteBypass AVPlayer already owns the selection.
        if engine.videoRoute != .remoteBypass { engine.setNativeSubtitleRendering(engine.nativeSubtitleRenditionsServed) }
        #endif
    }

    /// Follows the playhead into and out of segments, skipping on entry when the viewer chose automatic skipping.
    /// Until the first frame the clock hasn't reached the start position, so it is ignored.
    private func follow(_ time: TimeInterval) {
        guard engine.hasFirstFrameReadyForDisplay else { return }
        let forward = time >= playhead
        // Back into the item after its credits were skipped, by whatever scrubber: it is still being watched.
        if time < playhead - 2 { creditsSkipped = false }
        playhead = time
        lastPosition = time
        let segment = plan?.segment(at: time)
        guard segment != skippableSegment else { return }
        skippableSegment = segment
        // Entering backwards uses up the segment's one go too, so a segment the viewer went back to stays.
        guard let segment, session?.context.settings.segmentSkipping == .automatic,
              autoSkipped.insert(segment.id).inserted, forward else { return }
        // Outside the clock's own change, since skipping can end playback.
        Task { if skippableSegment == segment { skipSegment() } }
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

    /// Ends the reported session, if one is running.
    private func endReporting() {
        guard let session, let reporter = session.reporter else { return }
        update { $0.reporter = nil }
        let last = state(at: finishedAt)
        if reporter.isNews(last) { onProgress?(session.plan.item, last.position, session.context.client) }
        let drain = reporter.stop(last)
        lastReports = drain
        onSessionEnded?(EndedSession(item: session.plan.item, client: session.context.client, position: last.position, reported: drain))
    }

    /// Reports where playback stands; false when that is nothing new.
    @discardableResult
    private func reportProgress(isPaused: Bool? = nil) -> Bool {
        guard let session, let reporter = session.reporter else { return false }
        let state = state(isPaused: isPaused)
        guard reporter.progress(state) else { return false }
        onProgress?(session.plan.item, state.position, session.context.client)
        return true
    }

    private func beat() {
        guard !reportProgress(), let session, case .transcode = session.plan.delivery, let id = session.plan.playSessionID else { return }
        Task { try? await session.context.client.keepTranscode(id) }
    }

    private func state(at position: TimeInterval? = nil, isPaused: Bool? = nil) -> PlaybackReporter.State {
        PlaybackReporter.State(position: position ?? self.position, isPaused: isPaused ?? (engine.state != .playing),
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
        // Direct play cut into 1 s segments starts and seeks sooner; 120 of them keep the old two minutes of lead.
        options.vodSegmentDuration = 1
        options.forwardBufferSegments = 120
        options.vodStartsPromptly = true
        options.boundsResumedHeadFetch = true
        options.externalSubtitles = plan.sidecarSubtitles.map {
            ExternalSubtitleTrack(url: $0.url, name: $0.name, language: $0.language, httpHeaders: plan.headers)
        }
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
