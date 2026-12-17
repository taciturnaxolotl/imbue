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
            switch try await channel.receive() {
            case .server(let address, let serverName, _):
                status = "Finding \(serverName)…"
                let server = try await ServerDiscovery.find(address, device: AppModel.device)
                status = nil
                return server
            case .notSignedIn:
                finish("Sign in to imbue on your iPhone first, then try again.")
            default:
                finish("Your iPhone answered with something unexpected.")
            }
        } catch {
            finish("Couldn't reach your iPhone: \(error.localizedDescription)")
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
            guard case .result(let approved, let error) = try await channel.receive() else { return finish(nil) }
            finish(approved ? "Approved. Signing in…" : error.map { "Your iPhone couldn't approve: \($0)" } ?? "Declined on your iPhone.")
        } catch {
            finish("The connection to your iPhone closed.")
        }
    }

    func cancel() {
        channel?.close()
        channel = nil
        status = nil
    }

    private func finish(_ status: String?) {
        channel?.close()
        channel = nil
        self.status = status
    }
}

/// "Sign In with iPhone", shown only where the system can pick a nearby device, presenting Apple's picker.
struct PhoneSignInButton: View {
    @Environment(\.devicePickerSupports) private var supports
    @State private var picking = false
    let picked: (NWEndpoint) -> Void

    var body: some View {
        if supports(.applicationService(name: Pairing.service), parameters: { .applicationService }) {
            Button { picking = true } label: {
                Label("Sign In with iPhone", systemImage: "iphone").frame(maxWidth: .infinity)
            }
            .fullScreenCover(isPresented: $picking) {
                DevicePicker(.applicationService(name: Pairing.service)) { endpoint in
                    picking = false
                    picked(endpoint)
                } label: {
                    Text("Open imbue on your iPhone, signed in to your server, then choose it here.")
                } fallback: {
                    Text("This Apple TV can't look for nearby devices.")
                } parameters: {
                    .applicationService
                }
            }
        }
    }
}
#endif
