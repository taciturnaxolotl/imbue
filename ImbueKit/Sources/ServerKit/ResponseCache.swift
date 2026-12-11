import CryptoKit
import Foundation
import Synchronization

/// The last answer to every GET, on disk, served when the server can't be reached so screens show what they last
/// showed. While `offline` is set, requests go straight to it instead of waiting out a timeout.
public enum ResponseCache {
    /// Set by whoever decides the server is out of reach.
    public static var offline: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// Marks, for the task that set it, that an answer came from the cache rather than the server.
    public final class Usage: Sendable {
        private let used = Mutex(false)
        public init() {}
        public var servedFromCache: Bool { used.withLock { $0 } }
        func mark() { used.withLock { $0 = true } }
    }

    @TaskLocal public static var usage: Usage?

    private static let state = Mutex(false)
    private static let directory = URL.cachesDirectory.appending(path: "responses", directoryHint: .isDirectory)

    static func store(_ data: Data, for url: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: url), options: .atomic)
    }

    static func cached(for url: URL) -> Data? {
        guard let data = try? Data(contentsOf: file(for: url)) else { return nil }
        usage?.mark()
        return data
    }

    /// Whether `error` means the server couldn't be reached, as opposed to answering with a failure.
    static func isUnreachable(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .cannotConnectToHost, .timedOut, .cannotFindHost, .networkConnectionLost,
                .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// Drops everything, as when signing out.
    public static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func file(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }
}
