import Foundation

public struct ItemQuery: Sendable, Hashable {
    public enum Sort: String, Sendable {
        case name = "SortName"
        case dateAdded = "DateCreated"
        /// When a show last gained an episode.
        case contentAdded = "DateLastContentAdded"
        case premiereDate = "PremiereDate"
        case rating = "CommunityRating"
    }

    public var parentID: String?
    public var types: [Item.Kind] = []
    public var recursive = false
    public var sort: Sort = .name
    public var descending = false
    public var favoritesOnly = false
    public var startIndex = 0
    public var limit = 100

    public init(parentID: String? = nil, types: [Item.Kind] = [], recursive: Bool = false, sort: Sort = .name,
                descending: Bool = false, favoritesOnly: Bool = false, startIndex: Int = 0, limit: Int = 100) {
        self.parentID = parentID
        self.types = types
        self.recursive = recursive
        self.sort = sort
        self.descending = descending
        self.favoritesOnly = favoritesOnly
        self.startIndex = startIndex
        self.limit = limit
    }
}

public enum ImageKind: String, Sendable {
    case primary = "Primary"
    case backdrop = "Backdrop"
    case thumb = "Thumb"
    case logo = "Logo"
}

/// The home screen's rows.
public struct Home: Sendable, Codable {
    public struct Latest: Sendable, Codable {
        public let library: Item
        public let items: [Item]
    }

    public var resume: [Item]
    public var nextUp: [Item]
    /// One row per movie, show or home video library, in the server's library order.
    public var latest: [Latest]
    public var favorites: [Item]

    public init(resume: [Item], nextUp: [Item], latest: [Latest], favorites: [Item]) {
        self.resume = resume
        self.nextUp = nextUp
        self.latest = latest
        self.favorites = favorites
    }

    public var isEmpty: Bool { resume.isEmpty && nextUp.isEmpty && latest.allSatisfy(\.items.isEmpty) && favorites.isEmpty }

    /// Several servers' homes as one: whatever was watched last leads Continue Watching wherever it lives, Next Up
    /// and Favorites take turns so no server crowds out the rest, and each library keeps its own row.
    public static func merged(_ homes: [Home]) -> Home {
        guard homes.count > 1 else { return homes.first ?? Home(resume: [], nextUp: [], latest: [], favorites: []) }
        let resume = homes.flatMap(\.resume).enumerated().sorted { a, b in
            let (x, y) = (a.element.userData?.lastPlayedDate ?? .distantPast, b.element.userData?.lastPlayedDate ?? .distantPast)
            return x != y ? x > y : a.offset < b.offset
        }
        return Home(resume: resume.map(\.element), nextUp: interleaved(homes.map(\.nextUp)), latest: homes.flatMap(\.latest),
                    favorites: interleaved(homes.map(\.favorites)))
    }

    /// The first of each list, then the second of each, and so on.
    public static func interleaved(_ lists: [[Item]]) -> [Item] {
        (0..<(lists.map(\.count).max() ?? 0)).flatMap { index in lists.compactMap { index < $0.count ? $0[index] : nil } }
    }
}

/// What a detail page shows: the full item, and around it what the server knows to go with it.
public struct ItemDetail: Sendable {
    public var item: Item
    /// A series' seasons, Specials last; empty for anything else.
    public var seasons: [Item]
    /// A season's episodes, with their media sources; empty for anything else.
    public var episodes: [Item] = []
    /// For a series or season, the episode the Play button starts.
    public var nextEpisode: Item?
    public var similar: [Item]

    public init(item: Item, seasons: [Item], episodes: [Item] = [], nextEpisode: Item? = nil, similar: [Item]) {
        self.item = item
        self.seasons = seasons
        self.episodes = episodes
        self.nextEpisode = nextEpisode
        self.similar = similar
    }

    /// The show's page opened on `episode`, which stays the one to play until the viewer finishes it. `fresh` is that
    /// episode as it stands now; one already watched when it was opened stays, being there to rewatch.
    public func focused(on episode: Item, fresh: Item?) -> ItemDetail {
        let current = fresh ?? episode
        guard episode.userData?.played == true || current.userData?.played != true else { return self }
        var detail = self
        detail.nextEpisode = current
        return detail
    }
}

public struct JellyfinClient: Sendable {
    public let session: Session
    let transport: Transport

    static let itemFields = "Overview,Genres,Taglines,ChildCount,DateCreated"

    public init(session: Session, urlSession: URLSession = .shared) {
        self.session = session
        transport = Transport(server: session.server, device: session.device, token: session.accessToken, urlSession: urlSession)
    }

    // MARK: sign in

    public static func login(to server: DiscoveredServer, username: String, password: String, device: DeviceIdentity,
                             urlSession: URLSession = .shared) async throws -> Session {
        struct Credentials: Encodable { let username: String; let pw: String }

        let transport = Transport(server: server.address, device: device, token: nil, urlSession: urlSession)
        let result: AuthenticationResult = try await transport.post("Users/AuthenticateByName", body: Credentials(username: username, pw: password))
        return result.session(on: server, device: device)
    }

    public func logout() async {
        _ = try? await transport.send("POST", "Sessions/Logout")
    }

    // MARK: browse

    /// Every browse call is scoped to the user and asks for the same fields unless told otherwise.
    private func get<T: Decodable>(_ path: String, _ query: [String: String?] = [:], fields: String = itemFields,
                                   as: T.Type = T.self) async throws -> T {
        try await transport.get(path, query: query.merging(["userId": session.user.id, "fields": fields]) { $1 })
    }

    private func list(_ path: String, _ query: [String: String?] = [:], fields: String = itemFields) async throws -> [Item] {
        try await get(path, query, fields: fields, as: Page<Item>.self).items
    }

    public func views() async throws -> [Item] { try await list("UserViews") }

    public func items(_ query: ItemQuery) async throws -> Page<Item> {
        try await get("Items", [
            "parentId": query.parentID,
            "includeItemTypes": query.types.isEmpty ? nil : query.types.map(\.rawValue).joined(separator: ","),
            "recursive": String(query.recursive),
            "sortBy": query.sort.rawValue + (query.sort == .name ? "" : ",SortName"),
            "sortOrder": query.descending ? "Descending" : "Ascending",
            "filters": query.favoritesOnly ? "IsFavorite" : nil,
            "startIndex": String(query.startIndex),
            "limit": String(query.limit),
            "enableTotalRecordCount": "true",
        ])
    }

    public func resume(limit: Int = 20) async throws -> [Item] {
        try await list("UserItems/Resume", ["limit": String(limit), "mediaTypes": "Video"])
    }

    public func nextUp(seriesID: Item.ID? = nil, limit: Int = 20) async throws -> [Item] {
        try await list("Shows/NextUp", ["limit": String(limit), "seriesId": seriesID])
    }

    /// A library's newest titles, those with something left to watch first; `Items/Latest` hides watched ones by default.
    public func latest(in library: Item, limit: Int = 20) async throws -> [Item] {
        let newest = try await items(ItemQuery(parentID: library.id, types: [.movie, .series, .video], recursive: true,
                                               sort: library.collectionType == .tvShows ? .contentAdded : .dateAdded,
                                               descending: true, limit: limit)).items
        // Sorted here, as the server would fill the whole row with unwatched titles.
        return newest.filter { $0.userData?.played != true } + newest.filter { $0.userData?.played == true }
    }

    public func favorites(limit: Int = 100) async throws -> [Item] {
        try await items(ItemQuery(types: [.movie, .series, .episode], recursive: true, favoritesOnly: true, limit: limit)).items
    }

    /// Titles the server considers alike, for a "More Like This" row.
    public func similar(to id: Item.ID, limit: Int = 12) async throws -> [Item] {
        try await list("Items/\(id)/Similar", ["limit": String(limit)])
    }

    public func item(_ id: Item.ID) async throws -> Item {
        try await get("Items/\(id)", fields: Self.itemFields + ",MediaSources")
    }

    /// The series' seasons in order, except Specials, which Jellyfin lists first, go last.
    public func seasons(of seriesID: Item.ID) async throws -> [Item] {
        let seasons = try await list("Shows/\(seriesID)/Seasons")
        return seasons.filter { !$0.isSpecials } + seasons.filter(\.isSpecials)
    }

    /// A season's episodes with their media sources, so a whole season's download size can be told up front.
    public func episodes(of seriesID: Item.ID, season seasonID: Item.ID) async throws -> [Item] {
        try await list("Shows/\(seriesID)/Episodes", ["seasonId": seasonID], fields: Self.itemFields + ",MediaSources")
    }

    /// The episode airing right after `episode`, across seasons; nil at the end of the show.
    public func episode(after episode: Item) async throws -> Item? {
        guard let seriesID = episode.seriesID else { return nil }
        let episodes = try await list("Shows/\(seriesID)/Episodes", ["isMissing": "false"], fields: "")
        guard let next = episode.following(in: episodes) else { return nil }
        return try await item(next.id)
    }

    /// The series' first `limit` unplayed episodes in airing order, specials left out.
    /// Never from the cache, which may still list one just watched.
    public func unwatchedEpisodes(of seriesID: Item.ID, limit: Int) async throws -> [Item] {
        let data = try await transport.send("GET", "Items", query: [
            "userId": session.user.id, "fields": Self.itemFields,
            "parentId": seriesID, "includeItemTypes": "Episode", "recursive": "true", "filters": "IsUnplayed",
            "isMissing": "false", "sortBy": "ParentIndexNumber,IndexNumber", "limit": String(limit + 20),
        ], cached: false)
        let episodes = try JSON.decoder.decode(Page<Item>.self, from: data).items
        return Array(episodes.filter { $0.parentIndexNumber != 0 }.prefix(limit))
    }

    /// Resume, next up, the latest in each video library and favorites, all at once; only the library list is required.
    public func home() async throws -> Home {
        async let resume = (try? self.resume()) ?? []
        async let nextUp = (try? self.nextUp()) ?? []
        async let favorites = (try? self.favorites(limit: 24)) ?? []
        let libraries = try await views().filter { [.movies, .tvShows, .homeVideos, nil].contains($0.collectionType) }
        let latest = try await concurrentMap(libraries) { Home.Latest(library: $0, items: (try? await self.latest(in: $0)) ?? []) }
        return await Home(resume: resume, nextUp: nextUp, latest: latest, favorites: favorites)
    }

    /// Every item `query` matches, `query.limit` at a time: the first page for the count, the rest at once.
    public func all(_ query: ItemQuery) async throws -> [Item] {
        let first = try await items(query)
        let starts = Array(stride(from: query.startIndex + query.limit, to: first.totalRecordCount, by: query.limit))
        let rest = try await concurrentMap(starts) { start in
            var page = query
            page.startIndex = start
            return try await items(page).items
        }
        return first.items + rest.joined()
    }

    /// The full item, its similar titles, a series' seasons or a season's episodes, and for both the episode to play next.
    /// Only the item itself and the seasons or episodes are required; the rest is best effort.
    public func detail(for item: Item) async throws -> ItemDetail {
        async let full = self.item(item.id)
        async let similar = item.type.hasSimilar ? (try? self.similar(to: item.id)) ?? [] : []
        switch item.type {
        case .series:
            async let nextUp = self.nextUp(seriesID: item.id, limit: 1)
            let seasons = try await self.seasons(of: item.id)
            // Not knowing isn't the same as nothing being in progress, which would offer the first episode again.
            let inProgress = try? await nextUp
            var next = inProgress?.first
            // Nothing in progress: the first season's next episode, which is Specials only when that's all there is.
            if inProgress != nil, next == nil, let season = seasons.first {
                next = (try? await episodes(of: item.id, season: season.id)).flatMap(Item.next(in:))
            }
            return try await ItemDetail(item: full, seasons: seasons, nextEpisode: next, similar: similar)
        case .season:
            let seriesID = if let id = item.seriesID { id } else { try await full.seriesID ?? "" }
            let episodes = try await self.episodes(of: seriesID, season: item.id)
            return try await ItemDetail(item: full, seasons: [], episodes: episodes, nextEpisode: Item.next(in: episodes), similar: similar)
        default:
            return try await ItemDetail(item: full, seasons: [], similar: similar)
        }
    }

    // MARK: account

    /// What Settings shows about the signed-in user beyond the session: their picture, role and the server's version.
    public struct Account: Sendable, Hashable {
        public let imageURL: URL?
        public let isAdministrator: Bool
        /// Whether the server lets this user fetch original files (`Items/{id}/Download`).
        public let canDownload: Bool
        public let serverVersion: String
    }

    public func account() async throws -> Account {
        struct Me: Decodable {
            struct Policy: Decodable { let isAdministrator: Bool; let enableContentDownloading: Bool? }
            let primaryImageTag: String?
            let policy: Policy?
        }
        async let me: Me = transport.get("Users/Me", query: ["userId": session.user.id])
        async let info: ServerInfo = transport.get("System/Info/Public")
        let (user, server) = try await (me, info)
        let image = user.primaryImageTag.map {
            transport.url("Users/\(session.user.id)/Images/Primary", ["tag": $0, "maxWidth": "400", "quality": "90"])
        }
        return Account(imageURL: image, isAdministrator: user.policy?.isAdministrator ?? false,
                       canDownload: user.policy?.enableContentDownloading ?? false, serverVersion: server.version)
    }

    /// Whether the server answers at all, from its cheapest unauthenticated endpoint.
    public func ping() async throws {
        try await transport.send("GET", "System/Info/Public", cached: false)
    }

    /// The server's name, version and id, unauthenticated and never from the cache.
    public func serverInfo() async throws -> ServerInfo {
        try JSON.decoder.decode(ServerInfo.self, from: try await transport.send("GET", "System/Info/Public", cached: false))
    }

    /// The server's own web dashboard.
    public var webURL: URL { session.server.appending(path: "web/") }

    // MARK: user data

    public func set(_ flag: UserFlag, _ on: Bool, item id: Item.ID) async throws {
        try await transport.send(on ? "POST" : "DELETE", "\(flag.path)/\(id)", query: ["userId": session.user.id])
    }

    /// Deletes the item and its files from the server, for everyone.
    public func delete(_ id: Item.ID) async throws {
        try await transport.send("DELETE", "Items/\(id)")
    }

    // MARK: urls

    /// Image urls are unauthenticated on Jellyfin, so they can go straight into `AsyncImage`.
    public func imageURL(_ item: Item, kind: ImageKind = .primary, maxWidth: Int) -> URL? {
        let source: (id: String, tag: String)? = switch kind {
        case .backdrop:
            item.backdropImageTags?.first.map { (item.id, $0) }
                ?? both(item.parentBackdropItemID, item.parentBackdropImageTags?.first)
        case .primary where item.type == .episode && !item.hasImage(.primary):
            both(item.seriesID, item.seriesPrimaryImageTag)
        case .logo:
            item.imageTags?["Logo"].map { (item.id, $0) } ?? both(item.parentLogoItemID, item.parentLogoImageTag)
        case .thumb:
            item.imageTags?["Thumb"].map { (item.id, $0) } ?? both(item.parentThumbItemID, item.parentThumbImageTag)
                ?? both(item.seriesID, item.seriesThumbImageTag)
        default:
            item.imageTags?[kind.rawValue].map { (item.id, $0) }
        }
        guard let source else { return nil }
        return transport.url("Items/\(source.id)/Images/\(kind.rawValue)", [
            "tag": source.tag, "maxWidth": String(maxWidth), "quality": "90",
        ])
    }

    /// The first of `kinds` the item has, its own or borrowed from a parent.
    public func imageURL(_ item: Item, preferring kinds: [ImageKind], maxWidth: Int) -> URL? {
        kinds.lazy.compactMap { imageURL(item, kind: $0, maxWidth: maxWidth) }.first
    }

    /// The item's page in Jellyfin's own web client.
    public func webURL(for item: Item) -> URL? {
        var components = URLComponents(url: webURL, resolvingAgainstBaseURL: false)
        components?.fragment = "/details?id=\(item.id)"
        return components?.url
    }
}

/// Transforms every element at once, keeping their order.
private func concurrentMap<T: Sendable, U: Sendable>(_ elements: [T], _ transform: @escaping @Sendable (T) async throws -> U)
    async throws -> [U] {
    try await withThrowingTaskGroup(of: (Int, U).self) { group in
        for (index, element) in elements.enumerated() {
            group.addTask { (index, try await transform(element)) }
        }
        var results = [U?](repeating: nil, count: elements.count)
        for try await (index, value) in group { results[index] = value }
        return results.compactMap { $0 }
    }
}

private func both<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
