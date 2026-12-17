import ServerKit
import SwiftUI

/// "123 456", easier to read across a room.
func spacedCode(_ code: String) -> String {
    code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
}

#if os(tvOS)
/// Signs in without typing, which only a TV needs; a phone or iPad has a keyboard and its own password manager.
/// Shows a Quick Connect code that a device already signed in approves, then takes over the session the server
/// issues to this one. Shows nothing when the server has Quick Connect off.
struct QuickConnectPanel: View {
    @Environment(AppModel.self) private var model
    let server: DiscoveredServer
    /// What a paired phone is doing with the code, in place of the hint.
    var status: String? = nil
    /// Each new code, for a paired phone to approve.
    var onCode: (String) -> Void = { _ in }
    @State private var code: String?
    @State private var trouble: String?

    var body: some View {
        VStack(spacing: 8) {
            if let code {
                Text("With a code").font(.headline).foregroundStyle(.secondary)
                Text(spacedCode(code))
                    .font(.system(size: Metrics.quickConnectDigits, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
                if let status {
                    Text(status).font(.callout).foregroundStyle(Color.imbueAccent).multilineTextAlignment(.center)
                } else {
                    Text("Approve it in imbue on another device (Settings, Sign In Another Device) or in Jellyfin on the web (Profile, Quick Connect).")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            } else if let trouble {
                Text(trouble).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: server) { await run() }
    }

    /// A fresh code whenever one expires, until the viewer signs in either way or leaves.
    private func run() async {
        while !Task.isCancelled {
            do {
                let pending = try await JellyfinClient.startQuickConnect(on: server, device: AppModel.device)
                code = pending.code
                trouble = nil
                onCode(pending.code)
                model.signIn(try await JellyfinClient.awaitApproval(of: pending))
                return
            } catch JellyfinError.quickConnectExpired {
                continue
            } catch JellyfinError.quickConnectDisabled {
                code = nil
                return
            } catch {
                guard !Task.isCancelled else { return }
                code = nil
                trouble = "Quick Connect isn't available right now: \(error.localizedDescription)"
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

#endif

/// Approves the code another device shows, signing it in as this user on this server. That device gets its
/// own token; nothing of this device's session leaves it.
struct ApproveSignInSheet: View {
    @Environment(\.client) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?
    @State private var approved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("123456", text: $code)
                        .font(.title.monospacedDigit())
                        .textContentType(.oneTimeCode)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .onChange(of: code) { code = String(code.filter(\.isNumber).prefix(6)); error = nil }
                } footer: {
                    Text("Enter the code the other device shows. It signs in as \(client.session.user.name) on \(client.session.serverName).")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                if approved {
                    Section { Label("Approved. The other device is signing in.", systemImage: "checkmark.circle.fill") }
                }
            }
            .navigationTitle("Sign In Another Device")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(approved ? "Done" : "Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Approve") { Task { await approve() } }
                        .disabled(code.count != 6 || busy || approved)
                }
            }
            .imbueScreen()
        }
    }

    private func approve() async {
        busy = true
        defer { busy = false }
        do {
            try await client.approveQuickConnect(code: code)
            approved = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
