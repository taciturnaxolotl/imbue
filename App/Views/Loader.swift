import ServerKit
import SwiftUI

/// Loads with the signed-in client, then refetches in place whenever watch state changes, and on pull to
/// refresh when `refreshable`, keeping the old value on screen meanwhile.
struct Loader<Value: Sendable, Content: View>: View {
    @Environment(\.client) private var client
    @Environment(AppModel.self) private var model
    private let refreshable: Bool
    private let load: (JellyfinClient) async throws -> Value
    private let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?
    @State private var attempt = 0
    @State private var refreshError: (any Error)?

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
                    attempt += 1
                }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // A failed background refetch keeps showing what was already there.
        .task(id: [model.libraryRevision, attempt]) { try? await fetch() }

        if refreshable {
            loaded
                .refreshable {
                    do { try await fetch() } catch { refreshError = error }
                }
                .alert("Couldn't refresh", isPresented: Binding { refreshError != nil } set: { if !$0 { refreshError = nil } },
                       presenting: refreshError) { _ in } message: { Text($0.localizedDescription) }
        } else {
            loaded
        }
    }

    /// Shows the new value; a failure replaces the screen only when nothing loaded yet, and throws otherwise.
    private func fetch() async throws {
        do {
            let value = try await load(client)
            guard !Task.isCancelled else { return }
            result = .success(value)
        } catch {
            guard !Task.isCancelled else { return }
            if case .success = result { throw error }
            result = .failure(error)
        }
    }
}

struct LoadFailure: View {
    let error: any Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error.localizedDescription)
        } actions: {
            Button("Try again", action: retry)
        }
    }
}

struct NothingHere: View {
    var hint: String?

    var body: some View {
        ContentUnavailableView("Nothing here", systemImage: "tray", description: hint.map(Text.init))
    }
}
