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

    public static func publicInfo(at server: URL, urlSession: URLSession = .shared) async throws -> ServerInfo {
        let transport = Transport(server: server, device: DeviceIdentity(device: "", deviceID: "", version: ""), token: nil, urlSession: urlSession)
        return try await transport.get("System/Info/Public")
    }

    public static func login(server: URL, username: String, password: String, device: DeviceIdentity,
                             urlSession: URLSession = .shared) async throws -> Session {
        struct Credentials: Encodable { let username: String; let pw: String }
        struct Result: Decodable { let user: User; let accessToken: String }

        let info = try await publicInfo(at: server, urlSession: urlSession)
        let transport = Transport(server: server, device: device, token: nil, urlSession: urlSession)
        let result: Result = try await transport.post("Users/AuthenticateByName", body: Credentials(username: username, pw: password))
        return Session(server: server, serverName: info.serverName, user: result.user, accessToken: result.accessToken, device: device)
    }

    public func logout() async {
        _ = try? await transport.send("POST", "Sessions/Logout")
    }

    // MARK: browse

    private var user: String { session.user.id }

    public func views() async throws -> [Item] {
        try await transport.get("UserViews", query: ["userId": user], as: Page<Item>.self).items
    }

    public func items(_ query: ItemQuery) async throws -> Page<Item> {
        try await transport.get("Items", query: [
            "userId": user,
            "parentId": query.parentID,
            "includeItemTypes": query.types.isEmpty ? nil : query.types.map(\.rawValue).joined(separator: ","),
            "recursive": String(query.recursive),
            "searchTerm": query.searchTerm,
            "sortBy": query.sort.rawValue + (query.sort == .name ? "" : ",SortName"),
            "sortOrder": query.descending ? "Descending" : "Ascending",
            "filters": query.favoritesOnly ? "IsFavorite" : nil,
            "startIndex": String(query.startIndex),
            "limit": String(query.limit),
            "fields": Self.itemFields,
            "enableTotalRecordCount": "true",
        ])
    }

    public func search(_ term: String, limit: Int = 50) async throws -> [Item] {
        try await items(ItemQuery(types: [.movie, .series, .episode], recursive: true, searchTerm: term, limit: limit)).items
    }

    public func resume(limit: Int = 20) async throws -> [Item] {
        try await transport.get("UserItems/Resume", query: [
            "userId": user, "limit": String(limit), "mediaTypes": "Video", "fields": Self.itemFields,
        ], as: Page<Item>.self).items
    }

    public func nextUp(limit: Int = 20) async throws -> [Item] {
        try await transport.get("Shows/NextUp", query: [
            "userId": user, "limit": String(limit), "fields": Self.itemFields,
        ], as: Page<Item>.self).items
    }

    public func latest(in parentID: String, limit: Int = 20) async throws -> [Item] {
        try await transport.get("Items/Latest", query: [
            "userId": user, "parentId": parentID, "limit": String(limit), "fields": Self.itemFields,
        ])
    }

    public func item(_ id: Item.ID) async throws -> Item {
        try await transport.get("Items/\(id)", query: ["userId": user])
    }

    public func seasons(of seriesID: Item.ID) async throws -> [Item] {
        try await transport.get("Shows/\(seriesID)/Seasons", query: ["userId": user, "fields": Self.itemFields], as: Page<Item>.self).items
    }

    public func episodes(of seriesID: Item.ID, season seasonID: Item.ID) async throws -> [Item] {
        try await transport.get("Shows/\(seriesID)/Episodes", query: [
            "userId": user, "seasonId": seasonID, "fields": Self.itemFields,
        ], as: Page<Item>.self).items
    }

    // MARK: user data

    public func setPlayed(_ played: Bool, item id: Item.ID) async throws {
        try await transport.send(played ? "POST" : "DELETE", "UserPlayedItems/\(id)", query: ["userId": user])
    }

    public func setFavorite(_ favorite: Bool, item id: Item.ID) async throws {
        try await transport.send(favorite ? "POST" : "DELETE", "UserFavoriteItems/\(id)", query: ["userId": user])
    }

    // MARK: images

    /// Image urls are unauthenticated on Jellyfin, so they can go straight into `AsyncImage`.
    public func imageURL(_ item: Item, kind: ImageKind = .primary, maxWidth: Int) -> URL? {
        let source: (id: String, tag: String)? = switch kind {
        case .backdrop:
            item.backdropImageTags?.first.map { (item.id, $0) }
                ?? zip(item.parentBackdropItemId, item.parentBackdropImageTags?.first)
        case .primary where item.type == .episode && item.imageTags?["Primary"] == nil:
            zip(item.seriesId, item.seriesPrimaryImageTag)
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
