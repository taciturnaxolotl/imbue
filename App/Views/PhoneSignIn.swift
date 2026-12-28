#if os(tvOS)
import DeviceDiscoveryUI
import Network
import ServerKit
import SwiftUI

/// The TV's half of signing in from the iPhone: picks the phone, learns its server, then hands it the Quick
/// Connect code to approve. The code panel keeps working alongside, so a refused or broken link costs nothing.
@MainActor
@Observable
final class PhoneSignIn {
    /// What the link is doing, for the login screen; nil when idle.
    private(set) var status: String?
    private var channel: Pairing.Channel?

    /// Connects to the picked phone and finds the server it's signed in to.
    func pair(with endpoint: NWEndpoint) async -> DiscoveredServer? {
        cancel()
        let channel = Pairing.Channel(to: endpoint)
        self.channel = channel
        status = "Connecting to your iPhone…"
        do {
            try await channel.open()
            try await channel.send(.hello(deviceName: AppModel.device.device))
            let answer = try await channel.receive()
            guard self.channel === channel else { return nil }
            switch answer {
            case .server(let address, let serverName, _):
                status = "Finding \(serverName)…"
                let server = try await ServerDiscovery.find(address, device: AppModel.device)
                guard self.channel === channel else { return nil }
                status = nil
                return server
            case .notSignedIn:
                finish(channel, "Sign in to imbue on your iPhone first, then try again.")
            default:
                finish(channel, "Your iPhone answered with something unexpected.")
            }
        } catch {
            finish(channel, "Couldn't reach your iPhone: \(error.localizedDescription)")
        }
        return nil
    }

    /// Sends a fresh code to the paired phone and waits for its owner. The panel's own polling signs in once
    /// the server sees the approval, so this only reports the phone's side.
    func offer(code: String) async {
        guard let channel else { return }
        status = "Check your iPhone to approve signing in."
        do {
            try await channel.send(.approve(code: code, deviceName: AppModel.device.device))
            guard case .result(let approved, let error) = try await channel.receive() else { return finish(channel, nil) }
            finish(channel, approved ? "Approved. Signing in…" : error.map { "Your iPhone couldn't approve: \($0)" } ?? "Declined on your iPhone.")
        } catch {
            finish(channel, "The connection to your iPhone closed.")
        }
    }

    func cancel() {
        channel?.close()
        channel = nil
        status = nil
    }

    /// Ends one attempt. Nothing if a newer one has replaced it, whose channel and status these no longer are.
    private func finish(_ channel: Pairing.Channel, _ status: String?) {
        guard self.channel === channel else { return }
        channel.close()
        self.channel = nil
        self.status = status
    }
}

/// "Sign In with iPhone", shown only where the system can pick a nearby device. The picker's label is itself the
/// button that brings up Apple's device picker.
struct PhoneSignInButton: View {
    @Environment(\.devicePickerSupports) private var supports
    let picked: (NWEndpoint) -> Void

    var body: some View {
        if supports(.applicationService(name: Pairing.service), parameters: { .applicationService }) {
            DevicePicker(.applicationService(name: Pairing.service), onSelect: picked) {
                Label("Sign In with iPhone", systemImage: "iphone").frame(maxWidth: .infinity)
            } fallback: {
                EmptyView()
            } parameters: {
                .applicationService
            }
        }
    }
}
#endif
