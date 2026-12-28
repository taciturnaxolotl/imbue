import CryptoKit
import Foundation
import Synchronization

/// The last answer to every GET, on disk, served when a server can't be reached so screens show what they last
/// showed. While a server is marked offline, its requests go straight to the cache instead of waiting out a timeout.
/// Each server has its own folder and its own offline mark, so one being down leaves the others live.
public enum ResponseCache {
    /// Marks `server` reachable or not; set by whoever watches it.
    public static func setOffline(_ offline: Bool, for server: URL) {
        state.withLock { if offline { $0.insert(key(server)) } else { $0.remove(key(server)) } }
    }

    public static func isOffline(_ server: URL) -> Bool {
        state.withLock { $0.contains(key(server)) }
    }

    /// Marks, for the task that set it, that an answer came from the cache rather than the server.
    public final class Usage: Sendable {
        private let used = Mutex(false)
        public init() {}
        public var servedFromCache: Bool { used.withLock { $0 } }
        func mark() { used.withLock { $0 = true } }
    }

    @TaskLocal public static var usage: Usage?
    /// For the task that sets it, answers come from the cache or not at all.
    @TaskLocal public static var only = false

    private static let state = Mutex(Set<String>())
    private static let root: URL = {
        // Before servers had folders of their own, answers sat loose in "responses"; nothing reads them now.
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "responses", directoryHint: .isDirectory))
        return URL.cachesDirectory.appending(path: "responses-by-server", directoryHint: .isDirectory)
    }()

    static func store(_ data: Data, for url: URL, server: URL) {
        let folder = directory(for: server)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: digest(url.absoluteString)), options: .atomic)
    }

    static func cached(for url: URL, server: URL) -> Data? {
        guard let data = try? Data(contentsOf: directory(for: server).appending(path: digest(url.absoluteString))) else { return nil }
        usage?.mark()
        return data
    }

    /// Whether `error` means the server couldn't be reached, as opposed to answering with a failure.
    public static func isUnreachable(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .cannotConnectToHost, .timedOut, .cannotFindHost, .networkConnectionLost,
                .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// Drops one server's answers, as when signing out of it.
    public static func clear(server: URL) {
        try? FileManager.default.removeItem(at: directory(for: server))
        setOffline(false, for: server)
    }

    /// Drops everything.
    public static func clear() {
        try? FileManager.default.removeItem(at: root)
        state.withLock { $0.removeAll() }
    }

    /// Scheme, host and port, which is what reaching a server depends on.
    static func key(_ server: URL) -> String {
        let scheme = server.scheme?.lowercased() ?? "http"
        let port = server.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(server.host()?.lowercased() ?? ""):\(port)"
    }

    private static func directory(for server: URL) -> URL {
        root.appending(path: digest(key(server)), directoryHint: .isDirectory)
    }

    private static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
