import Foundation
import ServerKit

/// Which rows Home shows and in what order. A row the layout hasn't seen, such as a new library's, joins shown,
/// after the row it follows by default.
struct HomeLayout: Codable, Equatable {
    enum Row: Hashable, Codable {
        case continueWatching, downloads, nextUp, favorites
        /// A library's newest items, by `HomeLayout.key(_:)`.
        case latest(library: String)
    }

    /// Names a library across servers, whose ids can repeat: "server/library", or the bare id before servers
    /// were recorded. Jellyfin ids are hex, so the slash can't be mistaken.
    static func key(_ library: Item) -> String {
        library.serverID.map { "\($0)/\(library.id)" } ?? library.id
    }

    /// Gives rows saved before servers were recorded the server they could only have come from.
    mutating func adopt(serverID: String) {
        func adopted(_ row: Row) -> Row {
            guard case .latest(let library) = row, !library.contains("/") else { return row }
            return .latest(library: "\(serverID)/\(library)")
        }
        order = order.map(adopted)
        hidden = Set(hidden.map(adopted))
    }

    var order: [Row] = []
    var hidden: Set<Row> = []

    /// Every row for these libraries, saved order first.
    func rows(libraries: [String]) -> [Row] {
        let available = [Row.continueWatching, .downloads, .nextUp] + libraries.map { Row.latest(library: $0) } + [.favorites]
        var rows = order.filter(available.contains)
        for (index, row) in available.enumerated() where !rows.contains(row) {
            let previous = available[..<index].last(where: rows.contains).flatMap { rows.firstIndex(of: $0) }
            rows.insert(row, at: previous.map { $0 + 1 } ?? 0)
        }
        return rows
    }

    func visibleRows(libraries: [String]) -> [Row] {
        rows(libraries: libraries).filter { !hidden.contains($0) }
    }

    private static let key = "homeLayout"

    static func load(from defaults: UserDefaults = .standard) -> HomeLayout {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HomeLayout.self, from: $0) } ?? HomeLayout()
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
