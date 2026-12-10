import ServerKit
import SwiftUI

/// Loads with the signed-in client, then refetches in place on pull to refresh and, when `followsLibrary`,
/// whenever watch state changes, keeping the old value on screen meanwhile.
struct Loader<Value: Sendable, Content: View>: View {
    @Environment(\.client) private var client
    @Environment(AppModel.self) private var model
    private let followsLibrary: Bool
    private let isEmpty: ((Value) -> Bool)?
    private let emptyHint: String?
    private let load: (JellyfinClient) async throws -> Value
    private let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?
    @State private var attempt = 0

    init(followsLibrary: Bool = true, isEmpty: ((Value) -> Bool)? = nil, emptyHint: String? = nil,
         _ load: @escaping (JellyfinClient) async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.followsLibrary = followsLibrary
        self.isEmpty = isEmpty
        self.emptyHint = emptyHint
        self.load = load
        self.content = content
    }

    var body: some View {
        Group {
            switch result {
            case .success(let value):
                content(value).overlay { if isEmpty?(value) == true { NothingHere(hint: emptyHint) } }
            case .failure(let error):
                LoadFailure(error: error) {
                    result = nil
                    attempt += 1
                }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .refreshable { await fetch() }
        .task(id: [followsLibrary ? model.libraryRevision : 0, attempt]) { await fetch() }
    }

    private func fetch() async {
        do {
            let value = try await load(client)
            guard !Task.isCancelled else { return }
            result = .success(value)
        } catch {
            // A failed background refresh keeps showing what was already there.
            guard !Task.isCancelled else { return }
            if case .success = result { return }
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
