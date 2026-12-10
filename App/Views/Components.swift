import ServerKit
import SwiftUI

/// The icon's dark-appearance palette: blue washes over a near-black.
extension Color {
    static let imbueAccent = Color(.displayP3, red: 0.578, green: 0.648, blue: 0.919)
    static let imbueDeep = Color(.displayP3, red: 0.336, green: 0.432, blue: 0.82)
    static let imbueInk = Color(.displayP3, red: 0.121, green: 0.182, blue: 0.434)
    static let imbueCream = Color(.displayP3, red: 0.936, green: 0.915, blue: 0.864)
    static let imbueIconBackground = Color(.displayP3, red: 0.073, green: 0.067, blue: 0.085)
    static let imbueBackground = Color(.displayP3, red: 0.05, green: 0.046, blue: 0.06)
    static let imbueSecondary = Color(white: 0.6)
    static let imbueFill = Color(.displayP3, red: 0.12, green: 0.115, blue: 0.14)
}

extension View {
    /// The deep navy, blue-tinted look every browse screen shares.
    func imbueScreen() -> some View {
        background(Color.imbueBackground.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .tint(.imbueAccent)
    }

    func cardButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderless)
        #else
        buttonStyle(.plain)
        #endif
    }

    func itemDestinations() -> some View {
        navigationDestination(for: Item.self) { ItemDestination(item: $0) }
            .navigationDestination(for: Shelf.self) { ShelfView(shelf: $0) }
    }
}

/// A server image that keeps its frame while loading; tries each kind in turn until one exists.
struct ItemImage: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let kinds: [ImageKind]
    let width: CGFloat

    init(item: Item, kind: ImageKind = .primary, width: CGFloat) {
        self.init(item: item, kinds: [kind], width: width)
    }

    init(item: Item, kinds: [ImageKind], width: CGFloat) {
        self.item = item
        self.kinds = kinds
        self.width = width
    }

    var body: some View {
        let url = kinds.lazy.compactMap { model.client?.imageURL(item, kind: $0, maxWidth: Int(width * 2)) }.first
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.imbueFill).overlay {
                    if url == nil || phase.error != nil {
                        Image(systemName: [.episode, .series, .season].contains(item.type) ? "tv" : "film")
                            .font(.title2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}

/// Loads on appearance and refetches in place when `refreshKey` changes, keeping the old value on screen meanwhile.
struct Loader<Value: Sendable, Content: View>: View {
    var refreshKey = 0
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var result: Result<Value, any Error>?
    @State private var attempt = 0

    var body: some View {
        Group {
            switch result {
            case .success(let value): content(value)
            case .failure(let error):
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("Try again") {
                        result = nil
                        attempt += 1
                    }
                }
            case nil: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [refreshKey, attempt]) {
            do {
                let value = try await load()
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
}

/// Where tapping an item goes: playable things and shows get a detail page, containers get a grid.
struct ItemDestination: View {
    let item: Item

    var body: some View {
        switch item.type {
        case .movie, .episode, .video, .musicVideo, .trailer, .series, .season: ItemDetailView(item: item)
        default: LibraryView(parent: item)
        }
    }
}

/// Bold row title with an orange "See All" that opens the full grid.
struct SectionHeader: View {
    let title: String
    var destination: Shelf?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 12)
            if let destination {
                NavigationLink(value: destination) {
                    Text("See All").font(.body.weight(.medium)).foregroundStyle(Color.imbueAccent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Metrics.screenPadding)
    }
}

func formatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "--:--" }
    let total = Int(seconds)
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "01:18:09", the way the resume button shows a position.
func formatClock(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
}

/// "2 hr 4 min", "46 min".
func formatRuntime(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    guard minutes >= 60 else { return "\(minutes) min" }
    return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
}

extension Item {
    var playedFraction: Double? {
        guard userData?.played != true else { return nil }
        if let percent = userData?.playedPercentage, percent > 0 { return min(percent / 100, 1) }
        guard let position = userData?.resumePosition, let runtime, runtime > 0 else { return nil }
        return min(position / runtime, 1)
    }

    var isUnwatched: Bool {
        if type == .series || type == .season { return (userData?.unplayedItemCount ?? 0) > 0 && userData?.playedPercentage == nil }
        return type.isPlayable && userData?.played != true && userData?.resumePosition == nil
    }

    var yearText: String? { productionYear.map(String.init) }
}
