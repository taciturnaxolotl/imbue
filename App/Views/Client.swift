import ServerKit
import SwiftUI

extension EnvironmentValues {
    /// Set once by the root while signed in. Written through this optional because SwiftUI reads a key before writing it.
    @Entry var signedInClient: JellyfinClient?

    /// The signed-in client, so browse screens never handle a signed-out state.
    var client: JellyfinClient {
        guard let signedInClient else { preconditionFailure("Read \\.client outside the signed-in tabs") }
        return signedInClient
    }
}
