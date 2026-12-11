import ServerKit
import SwiftUI

/// Loads with the signed-in client, then refetches in place whenever watch state changes, and on pull to
/// refresh when `refreshable`, keeping the old value on screen meanwhile.
/// Reloads on a new library revision or a retry, not when `load` changes; give it an `.id` for that.
struct Loader<Value: Sendable, Content: View>: View {
    @Environment(\.client) private var client
    @Environment(AppModel.self) private var model
    private let refreshable: Bool
    private let load: (JellyfinClient) async throws -> Value
    private let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?
    @State private var attempt = 0
    /// The revision `result` reflects, so coming back to the screen doesn't refetch it.
    @State private var loadedRevision: Int?

    init(refreshable: Bool = false, _ load: @escaping (JellyfinClient) async throws -> Value,
         @ViewBuilder content: @escaping (Value) -> Content) {
        self.refreshable = refreshable
        self.load = load
        self.content = content
    }

    var body: some View {
        let loaded = Group {
            switch result {
            case .success(let value): content(value)
            case .failure(let error):
                LoadFailure(error: error) {
                    result = nil
                    loadedRevision = nil
                    attempt += 1
                }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // A failed background refetch keeps showing what was already there.
        .task(id: [model.libraryRevision, attempt]) {
            guard model.libraryRevision != loadedRevision else { return }
            try? await fetch()
        }

        if refreshable {
            loaded.refreshable(alerting: fetch)
        } else {
            loaded
        }
    }

    /// Shows the new value; a failure replaces the screen only when nothing loaded yet, and throws otherwise.
    private func fetch() async throws {
        let revision = model.libraryRevision
        do {
            let value = try await load(client)
            guard !Task.isCancelled else { return }
            result = .success(value)
        } catch {
            guard !Task.isCancelled else { return }
            if case .success = result { throw error }
            result = .failure(error)
        }
        loadedRevision = revision
    }
}

extension View {
    /// Pull to refresh that says so when it fails.
    func refreshable(alerting action: @escaping @MainActor () async throws -> Void) -> some View {
        modifier(RefreshAlert(action: action))
    }
}

private struct RefreshAlert: ViewModifier {
    let action: @MainActor () async throws -> Void
    @State private var error: (any Error)?

    func body(content: Content) -> some View {
        content
            .refreshable {
                do { try await action() } catch { self.error = error }
            }
            .alert("Couldn't refresh", isPresented: Binding { error != nil } set: { if !$0 { error = nil } },
                   presenting: error) { _ in } message: { Text($0.localizedDescription) }
    }
}

/// Offers the Downloads tab too when there is something there to watch, as the server may be out of reach.
struct LoadFailure: View {
    @Environment(AppModel.self) private var model
    let error: any Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error.localizedDescription)
        } actions: {
            Button("Try again", action: retry)
            if model.tab != .downloads && model.downloads.hasCompleted {
                Button("Go to Downloads") { model.tab = .downloads }
            }
        }
    }
}

struct NothingHere: View {
    var hint: String?

    var body: some View {
        ContentUnavailableView("Nothing here", systemImage: "tray", description: hint.map(Text.init))
    }
}
