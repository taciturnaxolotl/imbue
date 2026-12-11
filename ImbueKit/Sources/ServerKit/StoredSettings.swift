import Foundation

/// Settings kept as JSON in UserDefaults under `defaultsKey`.
public protocol StoredSettings: Codable {
    init()
    static var defaultsKey: String { get }
}

extension StoredSettings {
    /// Saved values over the defaults, so a setting added since the last save doesn't reset the rest.
    public static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fresh = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Self())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: fresh.merging(saved) { $1 }) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: merged)) ?? Self()
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey)
    }
}
