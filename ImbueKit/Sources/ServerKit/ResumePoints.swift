import Foundation

/// Where this device left each item. Jellyfin drops a stop in the first 5% of a file (six minutes of a two hour
/// film), and takes a moment to answer with the ones it keeps; this fills in for both.
public struct ResumePoints: Codable, Sendable, Equatable {
    struct Point: Codable, Sendable, Equatable {
        let position: TimeInterval
        let date: Date
    }

    /// Sooner than this is a peek, not a start.
    static let minimum: TimeInterval = 30
    /// How much of an item counts as all of it, by Jellyfin's default.
    public static let finished = 0.9
    static let limit = 100
    private static let key = "resumePoints"

    private var points: [String: Point] = [:]

    public init() {}

    public static func load(from defaults: UserDefaults) -> ResumePoints {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ResumePoints.self, from: $0) } ?? ResumePoints()
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    public mutating func left(_ item: Item, at position: TimeInterval, account: String, on date: Date = .now) {
        let key = Self.key(item, account)
        guard let runtime = item.runtime, runtime > 0, position >= Self.minimum, position < runtime * Self.finished else {
            points[key] = nil
            return
        }
        points[key] = Point(position: position, date: date)
        if points.count > Self.limit, let oldest = points.min(by: { $0.value.date < $1.value.date }) { points[oldest.key] = nil }
    }

    public mutating func forget(_ item: Item, account: String) {
        points[Self.key(item, account)] = nil
    }

    /// `item` resuming from where this device left it, unless the server has seen it played or marked since.
    public func applied(to item: Item, account: String) -> Item {
        guard let point = points[Self.key(item, account)] else { return item }
        // The server dates a stop when the report lands, by its own clock.
        if let played = item.userData?.lastPlayedDate, played > point.date.addingTimeInterval(60) { return item }
        var item = item
        var data = item.userData ?? UserData()
        data.resumePosition = point.position
        data.playedPercentage = nil
        item.userData = data
        return item
    }

    private static func key(_ item: Item, _ account: String) -> String { "\(account)|\(item.id)" }
}
