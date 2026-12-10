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
    @ObservationIgnored private var session: (client: JellyfinClient, settings: PlayerSettings)?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    public init() throws {
        EngineLogFile.install()
        engine = try AetherEngine()
        engine.nativeAudioSessionActivationEnabled = true
        engine.deactivatesAudioSessionOnStop = true
        // AVKit owns Now Playing on the native route; the engine owns it on the software route.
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
        session = (client, settings)
        audioStream = plan.defaultAudioStream
        subtitleStream = plan.defaultSubtitleStream

        engine.setNowPlayingInfo(Self.nowPlayingInfo(for: plan.item))
        engine.setExternalMetadata(Self.metadata(for: plan.item))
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
        guard let plan else { return }
        if plan.method == .transcode { return renegotiate(audio: stream, subtitle: subtitleStream) }
        guard let id = plan.engineTrackID(for: stream) else { return }
        audioStream = stream
        engine.selectAudioTrack(index: id)
        reportProgress()
    }

    public func select(subtitle stream: MediaStream?) {
        guard let plan else { return }
        // A transcode burns picture subtitles into the video, so changing one means a new transcode.
        if plan.method == .transcode, [stream, subtitleStream].contains(where: { $0.map(Self.isBitmap) ?? false }) {
            return renegotiate(audio: audioStream, subtitle: stream)
        }
        if let stream {
            guard let id = plan.engineTrackID(for: stream) else { return }
            engine.selectSubtitleTrack(index: id)
        } else {
            engine.clearSubtitle()
        }
        subtitleStream = stream
        reportProgress()
    }

    /// Asks the server for a new transcode with these tracks, picking up where playback is now.
    private func renegotiate(audio: MediaStream?, subtitle: MediaStream?) {
        guard let plan, let session else { return }
        let position = engine.clock.currentTime
        Task {
            guard let next = try? await session.client.playbackPlan(
                for: plan.item, quality: plan.maxBitrate.map { .capped(megabits: max(1, $0 / 1_000_000)) } ?? .original,
                mediaSourceID: plan.mediaSource.id, startPosition: position,
                audioStreamIndex: audio?.index, subtitleStreamIndex: subtitle?.index ?? -1) else { return }
            try? await play(next, reportingTo: session.client, settings: session.settings)
        }
    }

    private static func isBitmap(_ stream: MediaStream) -> Bool {
        stream.isExternal != true && ["pgssub", "pgs", "dvdsub", "vobsub", "dvbsub", "dvb_subtitle"].contains(stream.codec?.lowercased() ?? "")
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
        options.nativeAudioTrackMenu = true
        options.serveIFramePlaylist = true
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

    private static func metadata(for item: Item) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value else { return nil }
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value as NSString
            entry.extendedLanguageTag = "und"
            return entry
        }
        return [
            entry(.commonIdentifierTitle, item.seriesName ?? item.name),
            entry(.iTunesMetadataTrackSubTitle, item.seriesName == nil ? nil : [item.episodeLabel, item.name].compactMap { $0 }.joined(separator: " · ")),
            entry(.commonIdentifierDescription, item.overview),
        ].compactMap { $0 }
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
