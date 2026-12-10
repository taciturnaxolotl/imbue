import ServerKit
import SwiftUI

private struct ClientKey: EnvironmentKey {
    static var defaultValue: JellyfinClient { preconditionFailure("Read \\.client outside the signed-in tabs") }
}

extension EnvironmentValues {
    /// The signed-in client, set once by `RootTabs` so browse screens never handle a signed-out state.
    var client: JellyfinClient {
        get { self[ClientKey.self] }
        set { self[ClientKey.self] = newValue }
    }
}
