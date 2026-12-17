import Foundation

/// What both sign-ins answer with: the user and a token issued to this device.
struct AuthenticationResult: Decodable {
    let user: User
    let accessToken: String

    func session(on server: DiscoveredServer, device: DeviceIdentity) -> Session {
        Session(server: server.address, serverName: server.info.serverName, user: user, accessToken: accessToken, device: device,
                serverID: server.info.id)
    }
}

/// A pending Quick Connect sign-in: the six digits to show, and the secret only this device holds.
public struct QuickConnectCode: Sendable, Hashable {
    public let code: String
    let secret: String
    public let server: DiscoveredServer
    let device: DeviceIdentity
}

extension JellyfinClient {
    struct QuickConnectState: Decodable {
        let authenticated: Bool
        let secret: String
        let code: String
    }

    /// Asks the server for a code that any signed-in device of the user can approve. The token that follows
    /// is issued to `device`, not to whoever approves, so each device keeps its own session.
    public static func startQuickConnect(on server: DiscoveredServer, device: DeviceIdentity,
                                         urlSession: URLSession = .shared) async throws -> QuickConnectCode {
        let transport = Transport(server: server.address, device: device, token: nil, urlSession: urlSession)
        let data: Data
        do {
            data = try await transport.send("POST", "QuickConnect/Initiate")
        } catch JellyfinError.unauthorized {
            throw JellyfinError.quickConnectDisabled
        }
        let state = try JSON.decoder.decode(QuickConnectState.self, from: data)
        return QuickConnectCode(code: state.code, secret: state.secret, server: server, device: device)
    }

    /// Polls until the code is approved, then signs in with it. Cancelling the task stops the polling.
    public static func awaitApproval(of code: QuickConnectCode, interval: Duration = .seconds(3),
                                     urlSession: URLSession = .shared) async throws -> Session {
        let transport = Transport(server: code.server.address, device: code.device, token: nil, urlSession: urlSession)
        do {
            while true {
                // Never from the response cache: a stored "not yet" would be answered forever.
                let data = try await transport.send("GET", "QuickConnect/Connect", query: ["secret": code.secret], cached: false)
                if try JSON.decoder.decode(QuickConnectState.self, from: data).authenticated { break }
                try await Task.sleep(for: interval)
            }
            struct Body: Encodable { let secret: String }
            let result: AuthenticationResult = try await transport.post("Users/AuthenticateWithQuickConnect", body: Body(secret: code.secret))
            return result.session(on: code.server, device: code.device)
        } catch JellyfinError.http(status: 404, _) {
            throw JellyfinError.quickConnectExpired
        }
    }

    /// Approves another device's code as this user. Never names a user: approving for someone else needs an admin.
    public func approveQuickConnect(code: String) async throws {
        let digits = code.filter(\.isNumber)
        do {
            try await transport.send("POST", "QuickConnect/Authorize", query: ["code": digits])
        } catch JellyfinError.http(status: 404, _) {
            throw JellyfinError.quickConnectExpired
        } catch JellyfinError.unauthorized {
            // Signed in, so a 401 here is the feature being off rather than a bad token.
            throw JellyfinError.quickConnectDisabled
        }
    }
}
