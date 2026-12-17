import Foundation
import Network
import Observation
import ServerKit

/// Whether the server can be reached, judged from the network path and from how requests fare. While offline it asks
/// the server again every so often, and says so once it answers.
@MainActor
@Observable
final class Connectivity {
    private(set) var isOffline = false
    private(set) var isChecking = false
    /// Asks the server something cheap; throws when it can't be reached.
    @ObservationIgnored var probe: @MainActor () async throws -> Void = {}
    /// Runs when the server answers again after being out of reach.
    @ObservationIgnored var onReconnect: @MainActor () -> Void = {}
    /// The server watched, whose cached answers stand in while it's out of reach.
    @ObservationIgnored var server: URL? {
        didSet {
            if let oldValue { ResponseCache.setOffline(false, for: oldValue) }
            if let server { ResponseCache.setOffline(isOffline, for: server) }
        }
    }
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var retries: Task<Void, Never>?

    private static let retryInterval = Duration.seconds(30)
    private static let probeTimeout = Duration.seconds(3)
    private static let unreachable: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotConnectToHost, .timedOut, .cannotFindHost, .networkConnectionLost,
    ]

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.pathChanged(satisfied: path.status == .satisfied) }
        }
        monitor.start(queue: .main)
    }

    /// Goes offline when `error` says the server couldn't be reached; any other failure means it answered.
    func report(_ error: any Error) {
        if let error = error as? URLError, Self.unreachable.contains(error.code) { goOffline() }
    }

    /// A request got through, so the server is reachable.
    func succeeded() {
        guard isOffline else { return }
        isOffline = false
        if let server { ResponseCache.setOffline(false, for: server) }
        retries?.cancel()
        retries = nil
        onReconnect()
    }

    /// Asks the server once, unless a check is already out.
    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let probe = probe
        do {
            // A server that stays silent this long counts as gone, rather than waiting out the request's own timeout.
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await probe() }
                group.addTask {
                    try await Task.sleep(for: Self.probeTimeout)
                    throw URLError(.timedOut)
                }
                try await group.next()
                group.cancelAll()
            }
            succeeded()
        } catch {
            report(error)
        }
    }

    /// Any change of network asks the server: leaving Wi-Fi for cellular keeps a route, but often not to a home server.
    private func pathChanged(satisfied: Bool) {
        if satisfied { Task { await check() } } else { goOffline() }
    }

    private func goOffline() {
        isOffline = true
        if let server { ResponseCache.setOffline(true, for: server) }
        guard retries == nil else { return }
        retries = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.retryInterval)
                await self?.check()
            }
        }
    }
}
