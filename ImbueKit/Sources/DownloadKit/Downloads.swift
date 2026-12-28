import Foundation
import Observation
import ServerKit
#if canImport(UIKit)
import UIKit
#endif

/// The items kept for offline playback and the queue fetching more. One download runs at a time, so a transcode has the server to itself and the queue reads in order.
/// Everything is fetched by background download tasks, which go on while the device sleeps: an original in one,
/// a transcode one segment after another, each started as the last lands, even from a background launch.
@MainActor
@Observable
public final class Downloads {
    /// The background session's identifier, for the app's `.backgroundTask(.urlSession(...))`.
    public static let sessionIdentifier = "sh.dunkirk.imbue.downloads"

    public private(set) var downloads: [Download] = []
    public private(set) var keptSeries: Set<Item.ID> = []
    public var settings = DownloadSettings.load() {
        didSet { settings.save() }
    }
    /// Whether the shown account's server lets its user fetch original files. Nil until known.
    public var canDownloadOriginals: Bool? { fallback.flatMap { originalsAllowed[Self.key($0)] } }
    /// How many episodes the last season download left out for want of space.
    public private(set) var lastSkippedForSpace = 0

    /// The download in flight; its task is nil while it is still being prepared.
    private struct Active {
        enum Stop { case pause, delete }

        let id: Item.ID
        var task: URLSessionTask?
        var stop: Stop?
        var startProgress: Double
        /// The transcode bytes landed when it started.
        var startLanded: Int64
    }

    /// Every signed-in account's client by server, so each download talks to the server it came from.
    @ObservationIgnored private var clients: [String: JellyfinClient] = [:]
    /// The account shown, for downloads saved before items recorded their server.
    @ObservationIgnored private var fallback: JellyfinClient?
    /// Per server, whether its user may fetch originals; a server's downloads wait until it's known.
    private var originalsAllowed: [String: Bool] = [:]
    /// Tells the servers what was watched here, before kept series ask them what is next.
    @ObservationIgnored public var sync: @MainActor () async -> Void = {}
    /// What is playing, whose file nothing but the viewer deletes.
    @ObservationIgnored public var playing: @MainActor () -> Item.ID? = { nil }
    /// False when the index is there but can't be read, as before the first unlock: saving would lose it.
    @ObservationIgnored private var canSave = false
    @ObservationIgnored private var active: Active?
    /// Servers that didn't answer, whose downloads wait for the next `refresh` while others' go on.
    @ObservationIgnored private var unreachable: Set<String> = []
    /// False until a relaunch has found the background tasks still running, so none is started twice.
    @ObservationIgnored private var reattached = false
    /// The latest start of a download, which a background launch waits for before the app is suspended again.
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var metering: Task<Void, Never>?
    @ObservationIgnored private var backgroundEventsDelivered = false
    @ObservationIgnored private var backgroundEventWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let storage: DownloadStorage
    @ObservationIgnored private let transfers: Transfers
    @ObservationIgnored private let session: URLSession
    #if canImport(UIKit)
    @ObservationIgnored private var observer: NSObjectProtocol?
    #endif

    public convenience init() {
        self.init(storage: .standard, sessionIdentifier: Self.sessionIdentifier)
    }

    init(storage: DownloadStorage, sessionIdentifier: String) {
        self.storage = storage
        transfers = Transfers(storage: storage)
        let configuration = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        // Jellyfin answers a segment only once the next is transcoded too: two minutes of media, or more on a slow server.
        configuration.timeoutIntervalForRequest = 600
        session = URLSession(configuration: configuration, delegate: transfers, delegateQueue: nil)

        load()
        markMissing()

        // Events wait for the running tasks to be found, so a relaunch knows whose they are.
        let events = transfers.events
        Task { [weak self, session] in
            self?.reattach(await session.allTasks)
            for await event in events { self?.handle(event) }
        }
        observeLifecycle()
    }

    /// Reads the index, keeping anything already asked for. One that can't be read yet is tried again on `refresh`.
    private func load() {
        guard !canSave, let index = storage.load() else { return }
        canSave = true
        let new = downloads
        downloads = index.downloads.map { download in
            var download = download
            // A transcode begun by a version that streamed it whole starts over, as segments.
            if download.state != .completed, download.plan?.isOriginal == false, download.transcode == nil { download.plan = nil }
            return download
        }
        downloads += new.filter { self[$0.id] == nil }
        keptSeries.formUnion(index.keptSeries)
    }

    // MARK: api

    public subscript(id: Item.ID) -> Download? { downloads.first { $0.id == id } }

    public func isDownloaded(_ item: Item) -> Bool { self[item.id]?.state == .completed }

    /// Bytes every download takes on disk, finished or partial.
    public var totalBytes: Int64 { downloads.reduce(0) { $0 + $1.bytesOnDisk } }

    /// Free space on the device for things the user asked for.
    public var availableCapacity: Int64? { storage.volume().available }

    /// The most downloads may take in all: the storage limit, within the device, short of the reserve when automatic.
    public var effectiveLimit: Int64? { budget.effectiveLimit }

    /// Whether `bytes` more fit beside the downloads here and on their way, deleting watched ones if need be.
    public func fits(_ bytes: Int64) -> Bool { budget.fits(bytes) }

    /// The best quality, from the original down, whose download of `item` would fit; nil when none would. The
    /// original counts only for a user who may download it, and only with a known size.
    public func largestQualityThatFits(_ item: Item) -> DownloadQuality? {
        DownloadQuality.allCases.first { quality in
            (quality != .original || canDownloadOriginals == true) && estimatedBytes(of: item, quality: quality).map(fits) == true
        }
    }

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
            guard let bytes = estimatedBytes(of: episode, quality: quality) else { return nil }
            total += bytes
        }
        return total
    }

    private func estimatedBytes(of item: Item, quality: DownloadQuality) -> Int64? {
        plan(for: item, quality: quality)?.estimatedBytes ?? item.runtime.flatMap(quality.estimatedBytes)
    }

    private var budget: StorageBudget {
        let volume = storage.volume()
        return StorageBudget(limit: settings.storageLimit, available: volume.available, capacity: volume.capacity, downloads: downloads)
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
                download.transcode = nil
            }
            if download.state.isFailure { download.transcode?.forgetUnappended() }
            download.state = .queued
        }
        unreachable = []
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

    /// A plan that plays the downloaded file, or nil when `item` isn't downloaded. It resumes at `item`'s own
    /// resume point, else where the download was left; `start` overrides both.
    public func localPlayback(for item: Item, from start: TimeInterval? = nil) -> PlaybackPlan? {
        guard let download = self[item.id], download.state == .completed, let source = download.mediaSource else { return nil }
        let file = storage.file(item.id, download.fileName)
        guard storage.exists(file) else {
            markMissing()
            return nil
        }
        let sidecars = download.sidecars.map {
            SidecarSubtitle(streamIndex: $0.streamIndex, url: storage.file(item.id, $0.file), name: $0.name, language: $0.language)
        }
        var played = download.item
        if let data = item.userData { played.userData = data }
        return PlaybackPlan(local: file, item: played, mediaSource: source, sidecarSubtitles: sidecars,
                            startPosition: start ?? played.userData?.resumePosition,
                            segments: download.segments)
    }

    /// Signs in or out of accounts. Downloads stay either way; only a signed-in server's fetch more or sync.
    /// `active` is the account shown, which downloads that don't know their server fall back to.
    public func connect(_ clients: [JellyfinClient], active: JellyfinClient?) {
        // Of two users on one server, the one shown.
        self.clients = Dictionary(((active.map { [$0] } ?? []) + clients).map { (Self.key($0), $0) }) { first, _ in first }
        fallback = active
        originalsAllowed = originalsAllowed.filter { self.clients[$0.key] != nil }
        // Downloads from before items carried their server can only be from the one account there was.
        if clients.count == 1, let serverID = clients[0].session.serverID, downloads.contains(where: { $0.item.serverID == nil }) {
            for download in downloads where download.item.serverID == nil { update(download.id) { $0.item.serverID = serverID } }
            save()
        }
        refresh()
    }

    /// Catches up with each server: permissions, progress made offline, kept series, then the queue. Runs on foreground too.
    public func refresh() {
        if !canSave {
            load()
            // Found late, so what was running when the index was saved has yet to be matched up.
            if canSave, reattached { Task { reattach(await session.allTasks) } }
        }
        markMissing()
        unreachable = []
        guard !clients.isEmpty || fallback != nil else { return }
        let servers = Array(clients.values) + (fallback.map { clients[Self.key($0)] == nil ? [$0] : [] } ?? [])
        Task {
            for client in servers where originalsAllowed[Self.key(client)] == nil {
                originalsAllowed[Self.key(client)] = try? await client.account().canDownload
            }
            await sync()
            for series in keptSeries { await keepUp(series) }
            pump()
        }
    }

    /// The client for a download's server; nil once signed out of it. One from before servers were recorded gets the account shown.
    private func client(for id: Item.ID) -> JellyfinClient? {
        guard let serverID = self[id]?.item.serverID else { return fallback }
        return clients[serverID] ?? fallback.flatMap { $0.session.serverID == nil ? $0 : nil }
    }

    private func originalsAllowed(for client: JellyfinClient) -> Bool? { originalsAllowed[Self.key(client)] }

    /// A server's id once known, else its address.
    private static func key(_ client: JellyfinClient) -> String {
        client.session.serverID ?? client.session.server.absoluteString
    }

    /// Shows a download, and judges whether it may go, by `item`'s watch state.
    public func watched(_ item: Item) {
        guard self[item.id] != nil else { return }
        update(item.id) { $0.item.userData = item.userData }
        save()
    }

    /// Marks downloads as watched or not, as an item or its whole show or season was.
    public func mark(_ item: Item, played: Bool) {
        for id in downloads.filter({ [$0.id, $0.item.seriesID, $0.item.seasonID].contains(item.id) }).map(\.id) {
            update(id) { download in
                var data = download.item.userData ?? UserData()
                data.played = played
                data.resumePosition = nil
                data.playedPercentage = nil
                download.item.userData = data
            }
        }
        save()
    }

    /// The server has heard that an episode ended: a watched one of a kept series makes way for the next.
    public func ended(_ item: Item) async {
        if let series = item.seriesID, keptSeries.contains(series), self[item.id]?.isWatched == true { await keepUp(series) }
    }

    /// Keeps the series' next `settings.keptEpisodes` unwatched episodes downloaded, or stops keeping it.
    public func keep(series id: Item.ID, _ on: Bool) {
        if on { keptSeries.insert(id) } else { keptSeries.remove(id) }
        save()
        if on { Task { await keepUp(id) } }
    }

    /// For the app's `.backgroundTask(.urlSession(Downloads.sessionIdentifier))`: returns once the system has
    /// delivered the background session's events and they are handled, the next transfer started included.
    public func handleBackgroundEvents() async {
        if backgroundEventsDelivered {
            backgroundEventsDelivered = false
        } else {
            await withCheckedContinuation { backgroundEventWaiters.append($0) }
        }
        await starting?.value
    }

    // MARK: queue

    /// Adds the playable ones of `new` not already here, in order until one won't fit, then saves once and starts the queue.
    private func enqueue(_ new: [Download]) {
        let new = new.filter { $0.item.type.isPlayable && self[$0.id] == nil }
        var fitting: [Download] = []
        var planned: Int64 = 0
        for download in new {
            planned += download.remainingBytes
            guard fits(planned) else { break }
            fitting.append(download)
        }
        lastSkippedForSpace = new.count - fitting.count
        guard !fitting.isEmpty else { return }
        downloads += fitting
        // The viewer asking is reason to try again.
        unreachable = []
        save()
        pump()
    }

    /// Starts the next queued download if none is running. One not yet prepared waits to know whether originals are allowed.
    private func pump() {
        guard active == nil, reattached,
              let next = downloads.first(where: { download in
                  guard download.state == .queued, let client = client(for: download.id), !unreachable.contains(Self.key(client)) else { return false }
                  return download.plan != nil || originalsAllowed(for: client) != nil
              }),
              let client = client(for: next.id) else { return }
        let id = next.id
        let canDownloadOriginals = originalsAllowed(for: client)
        active = Active(id: id, startProgress: next.fetchedFraction, startLanded: next.transcode?.receivedBytes ?? 0)
        update(id) { $0.state = .downloading(progress: $0.fetchedFraction) }
        startMetering()
        starting = Task {
            do {
                if self[id]?.plan == nil { try await prepare(id, client: client, canDownloadOriginals: canDownloadOriginals ?? false) }
                // A landed segment heard of meanwhile may have started the next already.
                guard active?.id == id, active?.stop == nil, active?.task == nil, let download = self[id] else {
                    if self[id] == nil { storage.remove(id) }
                    return
                }
                try makeRoom(for: download)
                active?.task = try launch(download, client: client)
                if active?.task == nil { finish(id, file: download.fileName, .completed) }
            } catch {
                guard active?.id == id else { return }
                active = nil
                if ResponseCache.isUnreachable(error) {
                    giveUp(on: client)
                    update(id) { $0.state = .queued }
                } else {
                    update(id) { $0.state = .failed(error.localizedDescription) }
                }
                save()
                pump()
            }
        }
    }

    /// Fetches what the download needs besides the media: the full item, its plan, a transcode's playlist,
    /// segments, artwork and text subtitles.
    private func prepare(_ id: Item.ID, client: JellyfinClient, canDownloadOriginals: Bool) async throws {
        guard let asked = self[id] else { return }
        let item = try await client.item(id)
        guard let source = item.mediaSources?.first else { throw DownloadError.noMedia }
        let plan = DownloadPlan(asked.quality, source: source, runtime: item.runtime, canDownloadOriginal: canDownloadOriginals,
                                audio: asked.audio, burnInSubtitle: asked.burnInSubtitle)
        try storage.makeFolder(id)

        // An original carries its embedded subtitles; a transcode keeps none, so every text one comes as a file.
        let texts = source.streams(.subtitle).filter { !$0.isBitmapSubtitle && (plan.isOriginal ? $0.isExternal == true : true) }
        async let transcode = Self.segmentedTranscode(of: plan, id: id, client: client)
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
        let segmented = try await transcode
        update(id) { download in
            download.item = item
            download.plan = plan
            download.transcode = segmented
            download.mediaSource = file
            download.fileName = "media." + (plan.isOriginal ? container : "mp4")
            download.sidecars = sidecars
            download.segments = segmentList
        }
        save()
    }

    /// Starts the media transfer: the original, or a transcode's next segment once those here are in its file. Nil
    /// when a transcode's file is whole.
    private func launch(_ download: Download, client: JellyfinClient) throws -> URLSessionTask? {
        guard let plan = download.plan else { throw DownloadError.noMedia }
        // tvOS can purge the folder of one already prepared.
        try storage.makeFolder(download.id)
        let task: URLSessionDownloadTask
        let file: String
        if plan.isOriginal {
            let resumeData = try? Data(contentsOf: storage.resumeData(download.id))
            task = resumeData.map { session.downloadTask(withResumeData: $0) }
                ?? session.downloadTask(with: request(client.downloadURL(download.id), client: client))
            file = download.fileName
        } else {
            guard var transcode = download.transcode else { throw DownloadError.unreadablePlaylist }
            let id = download.id
            let whole = storage.file(id, download.fileName)
            // tvOS can purge a partial download's file.
            if storage.fileSize(whole) < transcode.length { transcode.restart() }
            transcode.forgetMissing { storage.exists(storage.file(id, SegmentedTranscode.file($0))) }
            do {
                try transcode.append(into: whole) { storage.file(id, SegmentedTranscode.file($0)) }
            } catch is FMP4.Malformed where transcode.fetchAgain() {
                // Not a segment, such as a hotspot's sign-in page.
            }
            update(id) { download in
                download.transcode = transcode
                download.bytesOnDisk = transcode.receivedBytes
            }
            save()
            guard let part = transcode.next else { return nil }
            guard let url = client.transcodeSegmentURL(id, uri: transcode.parts[part].uri) else { throw DownloadError.unreadablePlaylist }
            task = session.downloadTask(with: request(url, client: client))
            file = SegmentedTranscode.file(part)
        }
        task.taskDescription = Transfers.describe(download.id, file: file)
        task.resume()
        return task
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
        guard let evicted = budget.evictions(for: download.remainingBytes, keeping: [download.id, playing()]) else {
            throw settings.storageLimit == .unlimited ? DownloadError.noSpace : DownloadError.overStorageLimit
        }
        delete(evicted)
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
        if stop == .pause, let id = active?.id, self[id]?.plan?.isOriginal == true, let download = task as? URLSessionDownloadTask {
            let file = storage.resumeData(id)
            download.cancel(byProducingResumeData: { try? $0?.write(to: file) })
        } else {
            task.cancel()
        }
    }

    // MARK: events

    private func handle(_ event: TransferEvent) {
        switch event {
        case .finished(let id, let file, let outcome):
            finish(id, file: file, outcome)
        case .backgroundEventsDelivered:
            if backgroundEventWaiters.isEmpty { backgroundEventsDelivered = true }
            backgroundEventWaiters.forEach { $0.resume() }
            backgroundEventWaiters = []
        }
    }

    private func finish(_ id: Item.ID, file: String, _ outcome: TransferOutcome) {
        // A relaunch may hear of a finished task it didn't find running; with nothing else in flight, that is the one.
        if active == nil, outcome == .completed, let download = self[id], download.state == .queued || download.progress != nil {
            active = Active(id: id, startProgress: download.fetchedFraction, startLanded: download.transcode?.receivedBytes ?? 0)
            update(id) { $0.state = .downloading(progress: $0.fetchedFraction) }
            startMetering()
        }
        guard let mine = active, mine.id == id else {
            // An original that finished while the app wasn't running, heard of after another download started.
            if outcome == .completed, let download = self[id], download.plan?.isOriginal == true, file == download.fileName, download.state != .completed {
                complete(id)
                save()
            }
            return pump()
        }
        transfers.forget(mine.task)
        update(id) { $0.inFlightBytes = 0 }
        var outcome = outcome
        if mine.stop == nil, outcome == .completed, let part = SegmentedTranscode.part(of: file) {
            do {
                if try advance(id, landed: part) { return }
            } catch {
                outcome = .interrupted(error.localizedDescription)
            }
        }
        active = nil
        switch (mine.stop, outcome) {
        case (.delete, _):
            storage.remove(id)
        case (.pause, _):
            update(id) { $0.state = .paused }
        case (nil, .completed):
            complete(id)
        case (nil, .interrupted(let reason)):
            // Progress made means the link, not the item, is the trouble: go again from where it got to.
            let moved = moved(mine)
            update(id) { $0.state = moved ? .queued : .failed(reason) }
        case (nil, .unavailable):
            // Progress made means it was only a hiccup.
            if !moved(mine), let client = client(for: id) { giveUp(on: client) }
            update(id) { $0.state = .queued }
        case (nil, .unusable(let reason)):
            try? FileManager.default.removeItem(at: storage.resumeData(id))
            update(id) { $0.state = .failed(reason) }
        }
        save()
        pump()
    }

    /// Whether a transfer that broke off left more here than it started with. A segment cut short is thrown away.
    private func moved(_ transfer: Active) -> Bool {
        guard let download = self[transfer.id] else { return false }
        if let transcode = download.transcode { return transcode.receivedBytes > transfer.startLanded }
        return (download.progress ?? 0) > transfer.startProgress && storage.exists(storage.resumeData(transfer.id))
    }

    /// Leaves a server's downloads for the next `refresh`, or a minute, whichever comes first.
    private func giveUp(on client: JellyfinClient) {
        let key = Self.key(client)
        guard unreachable.insert(key).inserted else { return }
        Task {
            try? await Task.sleep(for: .seconds(60))
            unreachable.remove(key)
            pump()
        }
    }

    /// Takes in a transcode's landed segment and starts the next; false once the file is whole.
    private func advance(_ id: Item.ID, landed part: Int) throws -> Bool {
        guard var download = self[id], download.transcode != nil else { throw DownloadError.unreadablePlaylist }
        guard let client = client(for: id) else { throw URLError(.userAuthenticationRequired) }
        download.transcode?.landed(part, bytes: storage.fileSize(storage.file(id, SegmentedTranscode.file(part))))
        update(id) { $0.transcode = download.transcode }
        active?.task = try launch(download, client: client)
        return active?.task != nil
    }

    private func complete(_ id: Item.ID) {
        try? FileManager.default.removeItem(at: storage.resumeData(id))
        update(id) { download in
            download.state = .completed
            download.bytesOnDisk = storage.size(id)
        }
    }

    // MARK: kept series

    /// Holds a kept series at its next unwatched episodes: queues those missing, deletes downloaded ones before them.
    private func keepUp(_ seriesID: Item.ID) async {
        let episode = downloads.first { $0.item.seriesID == seriesID }
        guard let client = episode.map({ client(for: $0.id) }) ?? fallback,
              let next = try? await client.unwatchedEpisodes(of: seriesID, limit: settings.keptEpisodes),
              // It may have been let go meanwhile.
              keptSeries.contains(seriesID) else { return }
        let watchedBefore = next.first?.airingOrder
        let stale = downloads.filter { download in
            guard download.item.seriesID == seriesID, download.id != playing(), !next.contains(where: { $0.id == download.id }) else { return false }
            let behind = watchedBefore.map { download.item.airingOrder.lexicographicallyPrecedes($0) } ?? true
            return download.isWatched || (behind && download.item.parentIndexNumber != 0)
        }
        delete(stale.map(\.id))
        download(next)
    }

    // MARK: housekeeping

    private func reattach(_ tasks: [URLSessionTask]) {
        let running = tasks.filter { $0.state == .running || $0.state == .suspended }
        let kept = active == nil ? running.first : active?.task
        for task in running where task !== kept { task.cancel() }
        if active == nil, let task = kept, let id = Transfers.id(of: task), self[id] != nil {
            active = Active(id: id, task: task, startProgress: self[id]?.progress ?? 0, startLanded: self[id]?.transcode?.receivedBytes ?? 0)
            startMetering()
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
        if canSave { storage.save(DownloadIndex(downloads: downloads, keptSeries: keptSeries)) }
    }

    private func saveArtwork(of item: Item, client: JellyfinClient) async {
        let urls = [ImageKind.primary: 600, .backdrop: 1280].compactMap { kind, width in
            client.imageURL(item, kind: kind, maxWidth: width).map { ($0, storage.artwork(item.id, kind).lastPathComponent) }
        }
        _ = await Self.fetch(urls, into: storage.folder(item.id), headers: [:])
    }

    /// A transcode's segments, read off its playlist; nil for an original.
    private nonisolated static func segmentedTranscode(of plan: DownloadPlan, id: Item.ID, client: JellyfinClient) async throws -> SegmentedTranscode? {
        guard case .transcode(let transcode) = plan.fetch else { return nil }
        let url = client.transcodePlaylistURL(id, source: plan.mediaSourceID, transcode, segmentLength: SegmentedTranscode.segmentLength)
        return try SegmentedTranscode(playlist: String(decoding: try await data(url, headers: client.headers), as: UTF8.self))
    }

    /// Small files fetched at once into the item's folder; returns the names that arrived.
    private nonisolated static func fetch(_ files: [(URL, String)], into folder: URL, headers: [String: String]) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            for (url, name) in files {
                group.addTask {
                    guard let data = try? await data(url, headers: headers), (try? data.write(to: folder.appending(path: name))) != nil else { return nil }
                    return name
                }
            }
            var arrived = Set<String>()
            for await name in group { if let name { arrived.insert(name) } }
            return arrived
        }
    }

    private nonisolated static func data(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw JellyfinError.http(status: status, body: "") }
        return data
    }

    // MARK: progress

    /// Publishes the running transfer's bytes and speed a few times a second, for as long as one runs.
    private func startMetering() {
        guard metering == nil else { return }
        metering = Task { [weak self] in
            var meter = (id: Item.ID?.none, TransferMeter())
            while let self, let active = self.active {
                if meter.id != active.id {
                    if let id = meter.id { self.update(id) { $0.clearSpeed() } }
                    meter = (active.id, TransferMeter())
                }
                let now = Date.now
                let written = transfers.bytesWritten(active.task)
                self.update(active.id) { download in
                    download.inFlightBytes = written
                    meter.1.record(download.bytesReceived, at: now)
                    download.bytesPerSecond = meter.1.speed(at: now)
                    download.averageBytesPerSecond = meter.1.average
                    if download.progress != nil { download.state = .downloading(progress: download.fetchedFraction) }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            if let id = meter.id { self?.update(id) { $0.clearSpeed() } }
            self?.metering = nil
        }
    }

    // MARK: lifecycle

    private func observeLifecycle() {
        #if canImport(UIKit)
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        #endif
    }
}

extension Download.State {
    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}
