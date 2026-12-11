import Foundation
import ServerKit

/// The last Home the server sent, kept on disk so offline Home looks the same as online.
enum HomeCache {
    private static let url = URL.cachesDirectory.appending(path: "home.json")

    static func load() -> Home? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Home.self, from: $0) }
    }

    static func save(_ home: Home) {
        try? JSONEncoder().encode(home).write(to: url, options: .atomic)
    }
}
