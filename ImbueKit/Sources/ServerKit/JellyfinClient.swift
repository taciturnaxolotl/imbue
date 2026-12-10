import Foundation

public struct ItemQuery: Sendable, Hashable {
    public enum Sort: String, Sendable, CaseIterable {
        case name = "SortName"
        case dateAdded = "DateCreated"
        case premiereDate = "PremiereDate"
        case rating = "CommunityRating"
        case random = "Random"
    }

    public var parentID: String?
    public var types: [Item.Kind] = []
    public var recursive = false
    public var searchTerm: String?
    public var sort: Sort = .name
    public var descending = false
    public var favoritesOnly = false
    public var startIndex = 0
    public var limit = 100

    public init(parentID: String? = nil, types: [Item.Kind] = [], recursive: Bool = false, searchTerm: String? = nil,
                sort: Sort = .name, descending: Bool = false, favoritesOnly: Bool = false, startIndex: Int = 0, limit: Int = 100) {
        self.parentID = parentID
        self.types = types
        self.recursive = recursive
        self.searchTerm = searchTerm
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

public struct JellyfinClient: Sendable {
    public let session: Session
    let transport: Transport

    static let itemFields = "Overview,Genres,Taglines,PrimaryImageAspectRatio,ChildCount"

    public init(session: Session, urlSession: URLSession = .shared) {
        self.session = session
        transport = Transport(server: session.server, device: session.device, token: session.accessToken, urlSession: urlSession)
    }

    // MARK: sign in

    public static func publicInfo(at server: URL, device: DeviceIdentity, urlSession: URLSession = .shared) async throws -> ServerInfo {
        try await Transport(server: server, device: device, token: nil, urlSession: urlSession).get("System/Info/Public")
    }

    public static func login(server: URL, username: String, password: String, device: DeviceIdentity,
                             urlSession: URLSession = .shared) async throws -> Session {
        struct Credentials: Encodable { let username: String; let pw: String }
        struct Result: Decodable { let user: User; let accessToken: String }

        let transport = Transport(server: server, device: device, token: nil, urlSession: urlSession)
        async let info = publicInfo(at: server, device: device, urlSession: urlSession)
        async let result: Result = transport.post("Users/AuthenticateByName", body: Credentials(username: username, pw: password))
        let (serverName, signedIn) = try await (info.serverName, result)
        return Session(server: server, serverName: serverName, user: signedIn.user, accessToken: signedIn.accessToken, device: device)
    }

    public func logout() async {
        _ = try? await transport.send("POST", "Sessions/Logout")
    }

    // MARK: browse

    /// Every browse call is scoped to the user and asks for the same fields.
    private func get<T: Decodable>(_ path: String, _ query: [String: String?] = [:], as: T.Type = T.self) async throws -> T {
        try await transport.get(path, query: query.merging(["userId": session.user.id, "fields": Self.itemFields]) { $1 })
    }

    private func list(_ path: String, _ query: [String: String?] = [:]) async throws -> [Item] {
        try await get(path, query, as: Page<Item>.self).items
    }

    public func views() async throws -> [Item] { try await list("UserViews") }

    public func items(_ query: ItemQuery) async throws -> Page<Item> {
        try await get("Items", [
            "parentId": query.parentID,
            "includeItemTypes": query.types.isEmpty ? nil : query.types.map(\.rawValue).joined(separator: ","),
            "recursive": String(query.recursive),
            "searchTerm": query.searchTerm,
            "sortBy": query.sort.rawValue + (query.sort == .name ? "" : ",SortName"),
            "sortOrder": query.descending ? "Descending" : "Ascending",
            "filters": query.favoritesOnly ? "IsFavorite" : nil,
            "startIndex": String(query.startIndex),
            "limit": String(query.limit),
            "enableTotalRecordCount": "true",
        ])
    }

    public func search(_ term: String, limit: Int = 50) async throws -> [Item] {
        try await items(ItemQuery(types: [.movie, .series, .episode], recursive: true, searchTerm: term, limit: limit)).items
    }

    public func resume(limit: Int = 20) async throws -> [Item] {
        try await list("UserItems/Resume", ["limit": String(limit), "mediaTypes": "Video"])
    }

    public func nextUp(seriesID: Item.ID? = nil, limit: Int = 20) async throws -> [Item] {
        try await list("Shows/NextUp", ["limit": String(limit), "seriesId": seriesID])
    }

    /// Unlike the other lists, `Items/Latest` answers with a bare array.
    public func latest(in parentID: String, limit: Int = 20) async throws -> [Item] {
        try await get("Items/Latest", ["parentId": parentID, "limit": String(limit)])
    }

    public func favorites(limit: Int = 100) async throws -> [Item] {
        try await items(ItemQuery(types: [.movie, .series, .episode], recursive: true, favoritesOnly: true, limit: limit)).items
    }

    /// Titles the server considers alike, for a "More Like This" row.
    public func similar(to id: Item.ID, limit: Int = 12) async throws -> [Item] {
        try await list("Items/\(id)/Similar", ["limit": String(limit)])
    }

    public func item(_ id: Item.ID) async throws -> Item {
        try await get("Items/\(id)")
    }

    public func seasons(of seriesID: Item.ID) async throws -> [Item] {
        try await list("Shows/\(seriesID)/Seasons")
    }

    public func episodes(of seriesID: Item.ID, season seasonID: Item.ID) async throws -> [Item] {
        try await list("Shows/\(seriesID)/Episodes", ["seasonId": seasonID])
    }

    // MARK: user data

    public func setPlayed(_ played: Bool, item id: Item.ID) async throws {
        try await transport.send(played ? "POST" : "DELETE", "UserPlayedItems/\(id)", query: ["userId": session.user.id])
    }

    public func setFavorite(_ favorite: Bool, item id: Item.ID) async throws {
        try await transport.send(favorite ? "POST" : "DELETE", "UserFavoriteItems/\(id)", query: ["userId": session.user.id])
    }

    // MARK: images

    /// Image urls are unauthenticated on Jellyfin, so they can go straight into `AsyncImage`.
    public func imageURL(_ item: Item, kind: ImageKind = .primary, maxWidth: Int) -> URL? {
        let source: (id: String, tag: String)? = switch kind {
        case .backdrop:
            item.backdropImageTags?.first.map { (item.id, $0) }
                ?? zip(item.parentBackdropItemID, item.parentBackdropImageTags?.first)
        case .primary where item.type == .episode && item.imageTags?["Primary"] == nil:
            zip(item.seriesID, item.seriesPrimaryImageTag)
        case .logo:
            item.imageTags?["Logo"].map { (item.id, $0) } ?? zip(item.parentLogoItemID, item.parentLogoImageTag)
        case .thumb:
            item.imageTags?["Thumb"].map { (item.id, $0) } ?? zip(item.parentThumbItemID, item.parentThumbImageTag)
                ?? zip(item.seriesID, item.seriesThumbImageTag)
        default:
            item.imageTags?[kind.rawValue].map { (item.id, $0) }
        }
        guard let source else { return nil }
        return transport.url("Items/\(source.id)/Images/\(kind.rawValue)", [
            "tag": source.tag, "maxWidth": String(maxWidth), "quality": "90",
        ])
    }
}

private func zip<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}
