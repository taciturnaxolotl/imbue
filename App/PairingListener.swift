#if os(iOS)
import Foundation
import Network
import ServerKit

/// A TV asking this phone to approve its sign-in, held until the owner decides.
struct SignInRequest: Identifiable {
    let id = UUID()
    let deviceName: String
    let code: String
    let decide: @MainActor (Bool) -> Void
}

/// Listens for a TV's sign-in request from launch, as Apple asks, so the TV's picker finds this phone.
/// Takes one TV at a time; the owner approves each code in a sheet before anything goes to the server.
@MainActor
final class PairingListener {
    private var listener: NWListener?
    private var current: Pairing.Channel?
    private unowned let model: AppModel

    init(model: AppModel) { self.model = model }

    func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(service: .init(applicationService: Pairing.service), using: .applicationService)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(Pairing.Channel(connection)) }
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { print("[imbue] pairing listener failed: \(error)") }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            print("[imbue] pairing listener couldn't start: \(error)")
        }
    }

    private func accept(_ channel: Pairing.Channel) {
        current?.close()
        current = channel
        Task { await serve(channel) }
    }

    private func serve(_ channel: Pairing.Channel) async {
        defer { if current === channel { current = nil }; channel.close() }
        do {
            try await channel.open()
            guard case .hello = try await channel.receive() else { return }
            guard let client = model.client else {
                try await channel.send(.notSignedIn)
                return
            }
            let session = client.session
            try await channel.send(.server(address: session.server.absoluteString, serverName: session.serverName, userName: session.user.name))

            guard case .approve(let code, let deviceName) = try await channel.receive(),
                  code.count == 6, code.allSatisfy(\.isNumber) else { return }
            // A newer TV's request replaces one still waiting, which counts as declined.
            model.pendingSignIn?.decide(false)
            let approved = await withCheckedContinuation { continuation in
                model.pendingSignIn = SignInRequest(deviceName: deviceName, code: code) { approved in
                    continuation.resume(returning: approved)
                }
            }
            guard approved else {
                try await channel.send(.result(approved: false, error: nil))
                return
            }
            do {
                try await client.approveQuickConnect(code: code)
                try await channel.send(.result(approved: true, error: nil))
            } catch {
                try await channel.send(.result(approved: false, error: error.localizedDescription))
            }
        } catch {
            print("[imbue] pairing ended: \(error)")
        }
    }
}
#endif
