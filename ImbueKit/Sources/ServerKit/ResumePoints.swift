import Foundation

/// What this device knows of how far each item was watched, written as it plays and the one place that is kept.
/// It stands in where the server has nothing yet: a stop Jellyfin drops (the first 5% of a file), one it is slow to
/// answer with, or anything watched offline, which waits here until the server has it.
public struct ResumePoints: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        public let itemID: Item.ID
        public let position: TimeInterval
        public let date: Date
        /// Watched to the end.
        public let played: Bool
        /// The item already counted as played when this was written, so finding it played says nothing new.
        let playedBefore: Bool
        let seriesID: Item.ID?
        let seasonID: Item.ID?
        /// Finished earlier, which the server has yet to hear of whatever happened since.
        public let owesPlayed: Bool
        /// The server hasn't confirmed it.
        public internal(set) var unsent: Bool
        /// The server has since dated the item, so finding no date there means it was marked unwatched.
        var dated = false
    }

    /// Sooner than this is a peek, not a start.
    static let minimum: TimeInterval = 30
    /// How much of an item counts as all of it, by Jellyfin's default.
    public static let finished = 0.9
    /// How far the server's clock may be from this device's.
    static let clockSlack: TimeInterval = 60
    static let limit = 200
    private static let key = "watchedHere"

    private var points: [String: Point] = [:]

    public init() {}

    public static func load(from defaults: UserDefaults) -> ResumePoints {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ResumePoints.self, from: $0) } ?? ResumePoints()
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// Playback of `item` stands at `position`.
    public mutating func watched(_ item: Item, to position: TimeInterval, account: String, on date: Date = .now) {
        let played = item.runtime.map { $0 > 0 && position >= $0 * Self.finished } ?? false
        let old = point(for: item.id, account: account)
        let owesPlayed = old.map { $0.unsent && ($0.played || $0.owesPlayed) } ?? false
        guard played || position >= Self.minimum else {
            if !owesPlayed { forget(item, account: account) }
            return
        }
        points[Self.key(item.id, account)] = Point(
            itemID: item.id, position: played ? 0 : position, date: date, played: played, playedBefore: owesPlayed || item.userData?.played == true,
            seriesID: item.seriesID, seasonID: item.seasonID, owesPlayed: owesPlayed, unsent: true)
        // Those the server has yet to hear of are the last to go.
        if points.count > Self.limit, let oldest = points.min(by: { ($0.value.unsent ? 1 : 0, $0.value.date) < ($1.value.unsent ? 1 : 0, $1.value.date) }) {
            points[oldest.key] = nil
        }
    }

    /// Drops what is known of an item, or of every episode of a show or season, as when it is marked by hand.
    public mutating func forget(_ item: Item, account: String) {
        points = points.filter { key, point in
            !key.hasPrefix(account + "|") || ![point.itemID, point.seriesID, point.seasonID].contains(item.id)
        }
    }

    public func point(for id: Item.ID, account: String) -> Point? { points[Self.key(id, account)] }

    /// What the account's server has yet to hear of, oldest first.
    public func unsent(account: String) -> [Point] {
        points.filter { $0.key.hasPrefix(account + "|") && $0.value.unsent }.map(\.value).sorted { $0.date < $1.date }
    }

    /// The server has `point`, unless playback has moved on since; `dated` once it is seen to date the item.
    public mutating func sent(_ point: Point, dated: Bool = false, account: String) {
        let key = Self.key(point.itemID, account)
        guard points[key]?.date == point.date else { return }
        points[key]?.unsent = false
        if dated { points[key]?.dated = true }
    }

    /// Takes over what an account knew under the id it had before its server's was learned.
    public mutating func rename(account old: String, to new: String) {
        for (key, point) in points where key.hasPrefix(old + "|") {
            points[key] = nil
            points[Self.key(point.itemID, new)] = point
        }
    }

    /// `item` as last watched here, unless the server knows better. `cached` when the item may be an old answer, whose
    /// lack of a date says nothing.
    public func applied(to item: Item, cached: Bool = false, account: String) -> Item {
        guard let point = point(for: item.id, account: account) else { return item }
        if Self.isNewer(item.userData, than: point), !(cached && item.userData?.lastPlayedDate == nil) { return item }
        var item = item
        var data = item.userData ?? UserData()
        data.resumePosition = point.played ? nil : point.position
        if point.played { data.played = true }
        data.playedPercentage = nil
        item.userData = data
        return item
    }

    /// Whether the server's word on an item came after `point`: watched since on another device, or marked by hand.
    public static func isNewer(_ data: UserData?, than point: Point) -> Bool {
        if let seen = data?.lastPlayedDate { if seen > point.date.addingTimeInterval(clockSlack) { return true } }
        // Marking unwatched clears the date.
        else if point.dated { return true }
        // Told of this point and holding a spot as recent, the server also knows what another device did since.
        if !point.unsent, data?.resumePosition != nil, let seen = data?.lastPlayedDate, seen > point.date.addingTimeInterval(-clockSlack) { return true }
        return data?.played == true && !point.played && !point.playedBefore
    }

    /// Whether the server's word should stand over a `point` it never heard of. Within the clocks' slack, only another
    /// device that got further took over.
    public static func outranks(_ data: UserData, _ point: Point) -> Bool {
        if isNewer(data, than: point) { return true }
        guard let seen = data.lastPlayedDate, seen > point.date, !point.played else { return false }
        return (data.resumePosition ?? 0) > point.position
    }

    private static func key(_ id: Item.ID, _ account: String) -> String { "\(account)|\(id)" }
}
