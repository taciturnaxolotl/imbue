import AetherEngine
import ServerKit
import SwiftUI

/// Loads with the signed-in client, then refetches in place whenever watch state changes, and on pull to
/// refresh when `refreshable`, keeping the old value on screen meanwhile. While offline it shows what `offline`
/// builds from downloads instead, when that is anything.
/// Reloads on a new library revision or a retry, not when `load` changes; give it an `.id` for that.
/// Given an `initial` value it shows that at once and refetches in place.
struct Loader<Value: Sendable, Content: View>: View {
    @Environment(\.client) private var client
    @Environment(AppModel.self) private var model
    private let refreshable: Bool
    private let load: (JellyfinClient) async throws -> Value
    private let offline: ((OfflineLibrary) -> Value?)?
    private let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?
    @State private var attempt = 0
    /// The revision `result` reflects, so coming back to the screen doesn't refetch it.
    @State private var loadedRevision: Int?

    init(refreshable: Bool = false, initial: Value? = nil, _ load: @escaping (JellyfinClient) async throws -> Value,
         offline: ((OfflineLibrary) -> Value?)? = nil, @ViewBuilder content: @escaping (Value) -> Content) {
        self.refreshable = refreshable
        _result = State(initialValue: initial.map { .success($0) })
        self.load = load
        self.offline = offline
        self.content = content
    }

    var body: some View {
        // The cache answers offline with what the screen last showed; downloads stand in only when it has nothing.
        if model.isOffline, !hasValue, let value = offline?(model.offline) {
            content(value)
        } else {
            online
        }
    }

    @ViewBuilder private var online: some View {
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
        .task(id: [model.libraryRevision, attempt, model.isOffline ? 1 : 0]) {
            guard model.libraryRevision != loadedRevision || !hasValue else { return }
            // A failure from before going offline shouldn't sit on screen while the server is asked again.
            if case .failure = result { result = nil }
            try? await fetch()
        }

        if refreshable {
            loaded.refreshable(alerting: fetch)
        } else {
            loaded
        }
    }

    /// The resume point and next episode a detail page loaded, for tracing stale ones.
    private static func resumeNote(_ value: Value) -> String {
        guard let detail = value as? ItemDetail else { return "" }
        let next = detail.nextEpisode.map { ", next S\($0.parentIndexNumber ?? 0)E\($0.indexNumber ?? 0) played \($0.userData?.played == true)" } ?? ""
        return ", \(detail.item.name) resume \(Int(detail.item.userData?.resumePosition ?? 0))s played \(detail.item.userData?.played == true)\(next)"
    }

    private var hasValue: Bool {
        if case .success = result { true } else { false }
    }

    /// Shows the new value; a failure replaces the screen only when nothing loaded yet, and throws otherwise.
    private func fetch() async throws {
        let revision = model.libraryRevision
        do {
            let usage = ResponseCache.Usage()
            let value = try await ResponseCache.$usage.withValue(usage) { try await load(client) }
            EngineLog.emit("[imbue] loader rev \(revision) \(Value.self) \(Task.isCancelled ? "dropped (cancelled)" : "shown")\(Self.resumeNote(value))", category: .engine)
            guard !Task.isCancelled else { return }
            if usage.servedFromCache { model.connectivity.report(URLError(.notConnectedToInternet)) } else { model.connectivity.succeeded() }
            result = .success(value)
        } catch {
            guard !Task.isCancelled else { return }
            model.connectivity.report(error)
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

/// What went wrong with a retry; offline, that the page needs the server, as downloads show without it.
struct LoadFailure: View {
    @Environment(AppModel.self) private var model
    let error: any Error
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            if model.isOffline {
                Label("Not available offline", systemImage: "wifi.slash")
            } else {
                Label("Couldn't load", systemImage: "exclamationmark.triangle")
            }
        } description: {
            Text(model.isOffline ? "Downloaded movies and episodes still play." : error.localizedDescription)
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
