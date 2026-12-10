import Foundation
import ServerKit

/// Which rows Home shows and in what order. A library the layout hasn't seen joins before Favorites, shown.
struct HomeLayout: Codable, Equatable {
    enum Row: Hashable, Codable {
        case continueWatching, nextUp, favorites
        case latest(library: Item.ID)
    }

    var order: [Row] = []
    var hidden: Set<Row> = []

    /// Every row for these libraries, saved order first.
    func rows(libraries: [Item.ID]) -> [Row] {
        let available = [Row.continueWatching, .nextUp] + libraries.map(Row.latest) + [.favorites]
        var rows = order.filter(available.contains)
        for row in available where !rows.contains(row) {
            let favorites = rows.firstIndex(of: .favorites)
            if case .latest = row, let favorites { rows.insert(row, at: favorites) } else { rows.append(row) }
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
