import Foundation
import Observation
import ServerKit
#if canImport(UIKit)
import UIKit
#endif

/// The items kept for offline playback, the queue fetching more, and the progress made offline waiting for the
/// server. One download runs at a time, so a transcode has the server to itself and the queue reads in order.
@MainActor
@Observable
public final class Downloads {
    /// The background session's identifier, for the app's `.backgroundTask(.urlSession(...))`.
    public static let sessionIdentifier = "sh.dunkirk.imbue.downloads"
    /// The share of an item after which it counts as watched, as Jellyfin's default.
    static let playedFraction = 0.9
    /// Jellyfin won't start a transcode in an item's last 5 s, so a resume past this is as good as done.
    static let tailSeconds: TimeInterval = 6

    public private(set) var downloads: [Download] = []
    public private(set) var keptSeries: Set<Item.ID> = []
    public var settings = DownloadSettings.load() {
        didSet { settings.save() }
    }
    /// Whether the server lets this user fetch original files. Nil until known; nothing starts before then.
    public private(set) var canDownloadOriginals: Bool?

    /// The download in flight; its task is nil while it is still being prepared.
    private struct Active {
        enum Stop { case pause, delete, suspend }

        let id: Item.ID
        var task: URLSessionTask?
        var stop: Stop?
        var startProgress: Double
    }

    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var unsynced: [Item.ID: DownloadIndex.Unsynced] = [:]
    @ObservationIgnored private var active: Active?
    /// False until a relaunch has found the background tasks still running, so none is started twice.
    @ObservationIgnored private var reattached = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var backgroundEventsDelivered = false
    @ObservationIgnored private var backgroundEventWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let storage: DownloadStorage
    @ObservationIgnored private let transfers: Transfers
    @ObservationIgnored private let background: URLSession
    @ObservationIgnored private let foreground: URLSession
    #if canImport(UIKit)
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    #endif

    public convenience init() {
        self.init(storage: .standard, sessionIdentifier: Self.sessionIdentifier)
    }

    init(storage: DownloadStorage, sessionIdentifier: String) {
        self.storage = storage
        transfers = Transfers(storage: storage)
        let backgroundConfiguration = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        backgroundConfiguration.sessionSendsLaunchEvents = true
        background = URLSession(configuration: backgroundConfiguration, delegate: transfers, delegateQueue: nil)
        let foregroundConfiguration = URLSessionConfiguration.default
        foregroundConfiguration.waitsForConnectivity = true
        foregroundConfiguration.urlCache = nil
        foreground = URLSession(configuration: foregroundConfiguration, delegate: transfers, delegateQueue: nil)

        let index = storage.load()
        downloads = index.downloads.map { download in
            var download = download
            if case .downloading = download.state, download.plan?.isOriginal != true { download.state = .queued }
            return download
        }
        unsynced = index.unsynced
        keptSeries = index.keptSeries
        markMissing()

        let events = transfers.events
        Task { [weak self] in
            for await event in events { self?.handle(event) }
        }
        Task { [weak self] in
            guard let tasks = await self?.background.allTasks else { return }
            self?.reattach(tasks)
        }
        observeLifecycle()
    }

    // MARK: api

    public subscript(id: Item.ID) -> Download? { downloads.first { $0.id == id } }

    public func isDownloaded(_ item: Item) -> Bool { self[item.id]?.state == .completed }

    /// Bytes every download takes on disk, finished or partial.
    public var totalBytes: Int64 { downloads.reduce(0) { $0 + $1.bytesOnDisk } }

    /// What downloading `item` at `quality` (the default when nil) would fetch, for showing its size before
    /// starting. Nil when the item carries no media sources, as browse lists don't; a detail item does.
    public func plan(for item: Item, quality: DownloadQuality? = nil, audio: Int? = nil, burnInSubtitle: Int? = nil) -> DownloadPlan? {
        guard let source = item.mediaSources?.first else { return nil }
        return DownloadPlan(quality ?? settings.quality, source: source, runtime: item.runtime,
                            canDownloadOriginal: canDownloadOriginals ?? false, audio: audio, burnInSubtitle: burnInSubtitle)
    }

    /// About how many bytes downloading those of `episodes` not already here would take at `quality`; nil when
    /// any one can't be told, as an original without media sources can't.
    public func estimatedBytes(of episodes: [Item], quality: DownloadQuality) -> Int64? {
        var total: Int64 = 0
        for episode in episodes where self[episode.id] == nil {
            let bytes = plan(for: episode, quality: quality)?.estimatedBytes ?? episode.runtime.flatMap(quality.estimatedBytes)
            guard let bytes else { return nil }
            total += bytes
        }
        return total
    }

    /// How many of `episodes` are downloaded or on their way, read off the store.
    public func state(of episodes: [Item]) -> SeasonDownloadState {
        let mine = episodes.compactMap { self[$0.id] }
        let completed = mine.filter { $0.state == .completed }.count
        let fetched = mine.reduce(0) { $0 + ($1.state == .completed ? 1 : $1.progress ?? 0) }
        return SeasonDownloadState(total: episodes.count, completed: completed, pending: mine.count - completed,
                                   fraction: episodes.isEmpty ? 0 : fetched / Double(episodes.count))
    }

    /// Queues `item`. `audio` picks the one audio track a transcode keeps; `burnInSubtitle` burns a picture
    /// subtitle into one, which forces a transcode. Text subtitles always come along as files.
    public func download(_ item: Item, quality: DownloadQuality? = nil, audio: Int? = nil, burnInSubtitle: Int? = nil) {
        enqueue([Download(item: item, quality: quality ?? settings.quality, audio: audio, burnInSubtitle: burnInSubtitle)])
    }

    /// Queues those of `episodes` not already here, in airing order, as for a whole season.
    public func download(_ episodes: [Item], quality: DownloadQuality? = nil) {
        let sorted = episodes.sorted { $0.airingOrder.lexicographicallyPrecedes($1.airingOrder) }
        enqueue(sorted.map { Download(item: $0, quality: quality ?? settings.quality, audio: nil, burnInSubtitle: nil) })
    }

    /// Stops a download, keeping what it has fetched for `retry`.
    public func pause(_ id: Item.ID) {
        if active?.id == id { return stopActive(.pause) }
        guard self[id]?.state == .queued else { return }
        update(id) { $0.state = .paused }
        save()
    }

    /// Queues a paused, failed or missing download again. A missing one starts over, artwork and subtitles too.
    public func retry(_ id: Item.ID) {
        guard let state = self[id]?.state, [.paused, .missing].contains(state) || state.isFailure else { return }
        update(id) { download in
            if download.state == .missing {
                download.plan = nil
                download.checkpoint = TranscodeCheckpoint()
            }
            download.state = .queued
        }
        save()
        pump()
    }

    /// Removes a download in any state, cancelling it if it is running, and its files.
    public func delete(_ id: Item.ID) { delete([id]) }

    /// Removes every one of `ids` that is here, as `delete(_:)` does, saving once.
    public func delete(_ ids: some Sequence<Item.ID>) {
        let ids = Set(ids)
        downloads.removeAll { ids.contains($0.id) }
        save()
        for id in ids where id != active?.id { storage.remove(id) }
        if let id = active?.id, ids.contains(id) { stopActive(.delete) }
    }

    /// The saved picture of a download, `.primary` or `.backdrop`, as a file url.
    public func artworkURL(for id: Item.ID, kind: ImageKind) -> URL? {
        let url = storage.artwork(id, kind)
        return storage.exists(url) ? url : nil
    }

    /// A plan that plays the downloaded file, or nil when `item` isn't downloaded. It resumes where playback
    /// of the download got to offline, else at `item`'s own resume point; `start` overrides both.
    public func localPlayback(for item: Item, from start: TimeInterval? = nil) -> PlaybackPlan? {
        guard let download = self[item.id], download.state == .completed, let source = download.mediaSource else { return nil }
        let file = storage.file(item.id, download.fileName)
        guard storage.exists(file) else {
            markMissing()
            return nil
        }
        let offline = unsynced[item.id].map { $0.played ? 0 : $0.position }
        let sidecars = download.sidecars.map {
            SidecarSubtitle(streamIndex: $0.streamIndex, url: storage.file(item.id, $0.file), name: $0.name, language: $0.language)
        }
        return PlaybackPlan(local: file, item: download.item, mediaSource: source, sidecarSubtitles: sidecars,
                            startPosition: start ?? offline ?? (item.userData ?? download.item.userData)?.resumePosition,
                            segments: download.segments)
    }

    /// Signs in or out. Downloads stay either way; only a signed-in client fetches more or syncs.
    public func connect(_ client: JellyfinClient?) {
        self.client = client
        canDownloadOriginals = nil
        refresh()
    }

    /// Catches up with the server: permissions, progress made offline, kept series, then the queue. Runs on foreground too.
    public func refresh() {
        markMissing()
        guard let client else { return }
        Task {
            if canDownloadOriginals == nil { canDownloadOriginals = try? await client.account().canDownload }
            await syncProgress()
            pump()
        }
    }

    /// Records where a session of an item ended: on the download, so it resumes there offline, and for the server
    /// later if it missed the stop report. A watched episode of a kept series makes way for the next one.
    public func sessionEnded(_ id: Item.ID, at position: TimeInterval, reported: Bool) {
        guard let download = self[id] else { return }
        let played = download.item.runtime.map { position >= $0 * Self.playedFraction } ?? false
        update(id) { download in
            var data = download.item.userData ?? UserData()
            data.played = played || data.played == true
            data.resumePosition = played ? nil : position
            download.item.userData = data
        }
        if !reported { unsynced[id] = DownloadIndex.Unsynced(position: position, played: played) }
        save()
        guard played, let series = download.item.seriesID, keptSeries.contains(series) else { return }
        delete(id)
        Task { await keepUp(series) }
    }

    /// Keeps the series' next `settings.keptEpisodes` unwatched episodes downloaded, or stops keeping it.
    public func keep(series id: Item.ID, _ on: Bool) {
        if on { keptSeries.insert(id) } else { keptSeries.remove(id) }
        save()
        if on { Task { await keepUp(id) } }
    }

    /// For the app's `.backgroundTask(.urlSession(Downloads.sessionIdentifier))`: returns once the system has
    /// delivered the background session's events and they are handled.
    public func handleBackgroundEvents() async {
        guard !backgroundEventsDelivered else {
            backgroundEventsDelivered = false
            return
        }
        await withCheckedContinuation { backgroundEventWaiters.append($0) }
    }

    // MARK: queue

    /// Adds the playable ones of `new` not already here, then saves once and starts the queue.
    private func enqueue(_ new: [Download]) {
        let new = new.filter { $0.item.type.isPlayable && self[$0.id] == nil }
        guard !new.isEmpty else { return }
        downloads += new
        save()
        pump()
    }

    /// Starts the next queued download if none is running. In the background only a prepared original can
    /// start, as a background task; anything else waits for the app to come back.
    private func pump() {
        guard active == nil, reattached, let client, let canDownloadOriginals else { return }
        guard let next = downloads.first(where: { $0.state == .queued && (!isInBackground || $0.plan?.isOriginal == true) }) else { return }
        let id = next.id
        active = Active(id: id, startProgress: next.progress ?? next.transcodedFraction)
        update(id) { $0.state = .downloading(progress: $0.transcodedFraction) }
        Task {
            do {
                if self[id]?.plan == nil { try await prepare(id, client: client, canDownloadOriginals: canDownloadOriginals) }
                guard active?.id == id, active?.stop == nil, let download = self[id] else {
                    if self[id] == nil { storage.remove(id) }
                    return
                }
                try makeRoom(for: download)
                active?.task = try launch(download, client: client)
                if active?.task == nil { finish(id, .completed) }
            } catch {
                guard active?.id == id else { return }
                active = nil
                update(id) { $0.state = .failed(error.localizedDescription) }
                save()
                pump()
            }
        }
    }

    /// Fetches what the download needs besides the media: the full item, its plan, segments, artwork and text subtitles.
    private func prepare(_ id: Item.ID, client: JellyfinClient, canDownloadOriginals: Bool) async throws {
        guard let asked = self[id] else { return }
        let item = try await client.item(id)
        guard let source = item.mediaSources?.first else { throw DownloadError.noMedia }
        let plan = DownloadPlan(asked.quality, source: source, runtime: item.runtime, canDownloadOriginal: canDownloadOriginals,
                                audio: asked.audio, burnInSubtitle: asked.burnInSubtitle)
        try storage.makeFolder(id)

        // An original carries its embedded subtitles; a transcode keeps none, so every text one comes as a file.
        let texts = source.streams(.subtitle).filter { !$0.isBitmapSubtitle && (plan.isOriginal ? $0.isExternal == true : true) }
        async let segments = (try? client.mediaSegments(for: id)) ?? []
        async let artwork: Void = saveArtwork(of: item, client: client)
        let saved = await Self.fetch(texts.map { (client.subtitleURL(id, source: source.id, stream: $0.index), "subtitle-\($0.index).vtt") },
                                     into: storage.folder(id), headers: client.headers)
        let kept = texts.filter { saved.contains("subtitle-\($0.index).vtt") }

        let file: MediaSource
        switch plan.fetch {
        case .original:
            file = source
        case .transcode(let transcode):
            file = source.transcodedFile(audio: transcode.audioStreamIndex, codec: "aac", channels: transcode.audioChannels,
                                         subtitles: kept.map(\.index))
        }
        // A transcoded file renumbers its subtitles in the order given; an original keeps Jellyfin's numbers.
        let numbers = plan.isOriginal ? kept.map(\.index) : file.streams(.subtitle).map(\.index)
        let sidecars = zip(kept, numbers).map { stream, number in
            Download.Sidecar(streamIndex: number, file: "subtitle-\(stream.index).vtt", name: stream.label, language: stream.language)
        }
        let container = source.container?.split(separator: ",").first.map(String.init) ?? "mkv"
        let segmentList = await segments
        await artwork
        update(id) { download in
            download.item = item
            download.plan = plan
            download.mediaSource = file
            download.fileName = "media." + (plan.isOriginal ? container : "mp4")
            download.sidecars = sidecars
            download.segments = segmentList
        }
        save()
    }

    /// Starts the media transfer, or returns nil when a transcode already covers all but the tail Jellyfin won't start in.
    private func launch(_ download: Download, client: JellyfinClient) throws -> URLSessionTask? {
        guard let plan = download.plan else { throw DownloadError.noMedia }
        switch plan.fetch {
        case .original:
            let resumeData = try? Data(contentsOf: storage.resumeData(download.id))
            let task = resumeData.map { background.downloadTask(withResumeData: $0) }
                ?? background.downloadTask(with: request(client.downloadURL(download.id), client: client))
            task.taskDescription = Transfers.describe(download.id, file: download.fileName)
            task.resume()
            return task
        case .transcode(let transcode):
            let start = download.checkpoint.resumeTime
            if download.checkpoint.length > 0, let runtime = download.item.runtime, start > runtime - Self.tailSeconds { return nil }
            let url = client.transcodeURL(download.id, source: plan.mediaSourceID, transcode, from: start)
            return try transfers.startTranscode(request(url, client: client), id: download.id, file: download.fileName,
                                                from: download.checkpoint, in: foreground)
        }
    }

    private func request(_ url: URL, client: JellyfinClient) -> URLRequest {
        var request = URLRequest(url: url)
        client.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.allowsCellularAccess = settings.allowsCellular
        request.allowsExpensiveNetworkAccess = settings.allowsCellular
        request.allowsConstrainedNetworkAccess = settings.allowsCellular
        return request
    }

    /// Deletes watched downloads, oldest first, until this one fits under the storage limit and on the disk.
    private func makeRoom(for download: Download) throws {
        let needed = max(0, (download.plan?.estimatedBytes ?? 0) - download.bytesOnDisk)
        if let free = storage.freeBytes, free < needed { throw DownloadError.noSpace }
        guard let limit = settings.storageLimit else { return }
        guard let evicted = Download.evictions(from: downloads.filter { $0.id != download.id }, needed: needed, limit: limit) else {
            throw DownloadError.overStorageLimit
        }
        evicted.forEach(delete)
    }

    private func stopActive(_ stop: Active.Stop) {
        guard let task = active?.task else {
            // Still preparing: nothing to cancel, and the preparation notices it is no longer wanted.
            if let id = active?.id {
                if stop == .delete { storage.remove(id) } else { update(id) { $0.state = stop == .pause ? .paused : .queued } }
            }
            active = nil
            save()
            return pump()
        }
        active?.stop = stop
        if let download = task as? URLSessionDownloadTask, stop != .delete {
            let file = storage.resumeData(Transfers.id(of: task) ?? "")
            download.cancel(byProducingResumeData: { try? $0?.write(to: file) })
        } else {
            task.cancel()
        }
    }

    // MARK: events

    private func handle(_ event: TransferEvent) {
        switch event {
        case .progress(let id, let fraction):
            guard self[id]?.progress != nil else { return }
            update(id) { $0.state = .downloading(progress: fraction) }
        case .checkpoint(let id, let checkpoint):
            guard self[id] != nil else { return }
            update(id) { download in
                download.checkpoint = checkpoint
                download.bytesOnDisk = Int64(checkpoint.length)
                if download.progress != nil { download.state = .downloading(progress: download.transcodedFraction) }
            }
            if Date.now.timeIntervalSince(lastSave) > 5 { save() }
        case .finished(let id, let outcome):
            finish(id, outcome)
        case .backgroundEventsDelivered:
            if backgroundEventWaiters.isEmpty { backgroundEventsDelivered = true }
            backgroundEventWaiters.forEach { $0.resume() }
            backgroundEventWaiters = []
        }
    }

    private func finish(_ id: Item.ID, _ outcome: TransferOutcome) {
        let mine = active?.id == id ? active : nil
        if mine != nil { active = nil }
        guard mine != nil || self[id]?.progress != nil else { return pump() }
        switch (mine?.stop, outcome) {
        case (.delete, _):
            storage.remove(id)
        case (.pause, _):
            update(id) { $0.state = .paused }
        case (.suspend, _):
            update(id) { $0.state = .queued }
        case (nil, .completed) where endedEarly(id):
            fallthrough
        case (nil, .interrupted):
            // Progress made means the link, not the item, is the trouble: go again from where it got to.
            let moved = (self[id]?.progress ?? 0) > (mine?.startProgress ?? 1)
            update(id) { $0.state = moved ? .queued : .failed(outcome.reason) }
        case (nil, .completed):
            complete(id)
        case (nil, .unusable(let reason)):
            try? FileManager.default.removeItem(at: storage.resumeData(id))
            update(id) { download in
                download.checkpoint = TranscodeCheckpoint()
                download.bytesOnDisk = 0
                download.state = .failed(reason)
            }
        }
        save()
        pump()
        #if canImport(UIKit)
        // In the background nothing but an original, which needs no app time, can have started.
        if isInBackground { endBackgroundTime() }
        #endif
    }

    /// A transcode the server ended cleanly but before the item's tail, which counts as interrupted.
    private func endedEarly(_ id: Item.ID) -> Bool {
        guard let download = self[id], download.plan?.isOriginal == false, let runtime = download.item.runtime else { return false }
        return download.checkpoint.resumeTime < runtime - Self.tailSeconds
    }

    private func complete(_ id: Item.ID) {
        try? FileManager.default.removeItem(at: storage.resumeData(id))
        update(id) { download in
            download.state = .completed
            download.bytesOnDisk = storage.size(id)
        }
    }

    // MARK: offline progress and kept series

    /// Sends progress made offline to the server, then tops up kept series. Stops at the first unreachable request.
    private func syncProgress() async {
        guard let client else { return }
        for (id, progress) in unsynced {
            do {
                try await client.saveProgress(id, position: progress.position, played: progress.played)
                unsynced[id] = nil
            } catch JellyfinError.http(let status, _) where (400..<500).contains(status) {
                unsynced[id] = nil
            } catch {
                break
            }
        }
        save()
        for series in keptSeries { await keepUp(series) }
    }

    /// Holds a kept series at its next unwatched episodes: queues those missing, deletes downloaded ones before them.
    private func keepUp(_ seriesID: Item.ID) async {
        guard let client, let next = try? await client.unwatchedEpisodes(of: seriesID, limit: settings.keptEpisodes) else { return }
        let watchedBefore = next.first?.airingOrder
        let stale = downloads.filter { download in
            guard download.item.seriesID == seriesID, !next.contains(where: { $0.id == download.id }) else { return false }
            let behind = watchedBefore.map { download.item.airingOrder.lexicographicallyPrecedes($0) } ?? true
            return download.isWatched || (behind && download.item.parentIndexNumber != 0)
        }
        delete(stale.map(\.id))
        download(next)
    }

    // MARK: housekeeping

    private func reattach(_ tasks: [URLSessionTask]) {
        let running = tasks.filter { $0.state == .running || $0.state == .suspended }
        for task in running.dropFirst() { task.cancel() }
        if let task = running.first, let id = Transfers.id(of: task), self[id] != nil {
            active = Active(id: id, task: task, startProgress: self[id]?.progress ?? 0)
        }
        for download in downloads where download.progress != nil && download.id != active?.id {
            update(download.id) { $0.state = .queued }
        }
        reattached = true
        pump()
    }

    private func markMissing() {
        for download in downloads where download.state == .completed && !storage.exists(storage.file(download.id, download.fileName)) {
            update(download.id) { download in
                download.state = .missing
                download.bytesOnDisk = 0
            }
        }
    }

    private func update(_ id: Item.ID, _ change: (inout Download) -> Void) {
        guard let i = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[i])
    }

    private func save() {
        lastSave = .now
        storage.save(DownloadIndex(downloads: downloads, unsynced: unsynced, keptSeries: keptSeries))
    }

    private func saveArtwork(of item: Item, client: JellyfinClient) async {
        let urls = [ImageKind.primary: 600, .backdrop: 1280].compactMap { kind, width in
            client.imageURL(item, kind: kind, maxWidth: width).map { ($0, storage.artwork(item.id, kind).lastPathComponent) }
        }
        _ = await Self.fetch(urls, into: storage.folder(item.id), headers: [:])
    }

    /// Small files fetched at once into the item's folder; returns the names that arrived.
    private nonisolated static func fetch(_ files: [(URL, String)], into folder: URL, headers: [String: String]) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            for (url, name) in files {
                var request = URLRequest(url: url)
                headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
                group.addTask {
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          (try? data.write(to: folder.appending(path: name))) != nil else { return nil }
                    return name
                }
            }
            var arrived = Set<String>()
            for await name in group { if let name { arrived.insert(name) } }
            return arrived
        }
    }

    // MARK: lifecycle

    /// A running transcode gets the background time iOS allows, then stops at its last whole fragment until the app returns.
    private func observeLifecycle() {
        #if canImport(UIKit)
        isInBackground = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterBackground() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterForeground() }
            },
        ]
        #endif
    }

    #if canImport(UIKit)
    private func enterBackground() {
        isInBackground = true
        guard let active, self[active.id]?.plan?.isOriginal == false else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Transcode download") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTime() }
        }
    }

    private func enterForeground() {
        isInBackground = false
        endBackgroundTime()
        refresh()
    }

    private func endBackgroundTime() {
        if isInBackground, let id = active?.id, self[id]?.plan?.isOriginal == false { stopActive(.suspend) }
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif
}

extension Download.State {
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}
