import Foundation
import ServerKit

/// Which rows Home shows and in what order. A row the layout hasn't seen, such as a new library's, joins shown,
/// after the row it follows by default.
struct HomeLayout: Codable, Equatable {
    enum Row: Hashable, Codable {
        case continueWatching, downloads, nextUp, favorites
        case latest(library: Item.ID)
    }

    var order: [Row] = []
    var hidden: Set<Row> = []

    /// Every row for these libraries, saved order first.
    func rows(libraries: [Item.ID]) -> [Row] {
        let available = [Row.continueWatching, .downloads, .nextUp] + libraries.map(Row.latest) + [.favorites]
        var rows = order.filter(available.contains)
        for (index, row) in available.enumerated() where !rows.contains(row) {
            let previous = available[..<index].last(where: rows.contains).flatMap { rows.firstIndex(of: $0) }
            rows.insert(row, at: previous.map { $0 + 1 } ?? 0)
        }
        return rows
    }

    func visibleRows(libraries: [Item.ID]) -> [Row] {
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
