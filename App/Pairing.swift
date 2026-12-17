import Foundation
import Network
import ServerKit

/// Signing an Apple TV in from an iPhone over Apple's application service link, which the system pairs and
/// encrypts after the viewer picks the phone in the TV's device picker. The phone says which server it uses,
/// the TV asks that server for a Quick Connect code, and the phone approves it after asking its owner. Only the
/// server's address and a short-lived code cross the link; the phone's token never does.
enum Pairing {
    static let service = "imbue-signin"
    /// Bigger than any message here, so a confused peer can't make us buffer much.
    static let maxMessage = 16 * 1024

    enum Message: Codable, Sendable {
        /// TV to phone, first: who is asking.
        case hello(deviceName: String)
        /// Phone to TV: the server the phone is signed in to, and as whom.
        case server(address: String, serverName: String, userName: String)
        case notSignedIn
        /// TV to phone: the code its server gave it.
        case approve(code: String, deviceName: String)
        /// Phone to TV: what its owner decided, or why approving failed.
        case result(approved: Bool, error: String?)
    }

    enum Failure: Error, LocalizedError {
        case closed
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .closed: "The connection to your iPhone closed."
            case .tooLarge: "Your iPhone sent something unexpected."
            }
        }
    }

    /// Length-prefixed JSON over one connection, with async sends and receives.
    final class Channel: Sendable {
        let connection: NWConnection
        private let queue = DispatchQueue(label: "imbue.pairing")

        init(_ connection: NWConnection) { self.connection = connection }

        convenience init(to endpoint: NWEndpoint) {
            self.init(NWConnection(to: endpoint, using: .applicationService))
        }

        /// Starts the connection and waits until it can carry data.
        func open() async throws {
            let once = Once()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.run { continuation.resume() }
                    case .failed(let error), .waiting(let error): once.run { continuation.resume(throwing: error) }
                    case .cancelled: once.run { continuation.resume(throwing: Failure.closed) }
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }

        func send(_ message: Message) async throws {
            let body = try JSONEncoder().encode(message)
            var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
            frame.append(body)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: frame, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }

        func receive() async throws -> Message {
            let header = try await read(4)
            let length = Int(header.reduce(0) { $0 << 8 | UInt32($1) })
            guard length <= Pairing.maxMessage else { throw Failure.tooLarge }
            return try JSONDecoder().decode(Message.self, from: try await read(length))
        }

        func close() { connection.cancel() }

        private func read(_ count: Int) async throws -> Data {
            guard count > 0 else { return Data() }
            return try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let data, data.count == count { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: Failure.closed) }
                }
            }
        }
    }

    /// Resumes a continuation at most once, whichever connection state gets there first.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func run(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }
}
