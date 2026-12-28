import ServerKit
import SwiftUI

/// Played and favorite flags flipped on screen at once, then on the server, rolled back if the server refuses.
@MainActor
@Observable
final class FlagToggles {
    /// Flags toggled here that the fetched item doesn't show yet.
    private var pending: [UserFlag: Bool] = [:]
    /// The latest request per flag; each waits for the one before so the server sees them in order.
    @ObservationIgnored private var requests: [UserFlag: Task<Void, Never>] = [:]
    /// How many requests per flag the server has yet to answer.
    @ObservationIgnored private var unanswered: [UserFlag: Int] = [:]

    /// `item` with the pending toggles applied.
    func applied(to item: Item) -> Item {
        guard !pending.isEmpty else { return item }
        var item = item
        var data = item.userData ?? UserData()
        for (flag, on) in pending { data[keyPath: flag.field] = on }
        item.userData = data
        return item
    }

    /// The action flipping `flag` on `item`, which should already have the pending toggles applied.
    func action(_ flag: UserFlag, for item: Item, model: AppModel) -> DetailAction {
        let on = item.userData?[keyPath: flag.field] == true
        let title = switch flag {
        case .played: on ? "Mark as Unwatched" : "Mark as Watched"
        case .favorite: on ? "Remove from Favorites" : "Add to Favorites"
        }
        return DetailAction(title: title, symbol: flag == .played ? "eye" : "heart", isOn: on) {
            self.set(flag, !on, for: item, model: model)
        }
    }

    /// Drops the toggles a freshly fetched item now shows, or has moved on from since they were answered.
    func settle(with fresh: Item) {
        pending = pending.filter { fresh.userData?[keyPath: $0.key.field] != $0.value && unanswered[$0.key, default: 0] > 0 }
    }

    private func set(_ flag: UserFlag, _ on: Bool, for item: Item, model: AppModel) {
        pending[flag] = on
        let previous = requests[flag]
        unanswered[flag, default: 0] += 1
        requests[flag] = Task {
            defer { unanswered[flag, default: 0] -= 1 }
            await previous?.value
            do {
                try await model.set(flag, on, for: item)
            } catch {
                if pending[flag] == on { pending[flag] = nil }
            }
        }
    }
}

extension DetailAction {
    /// Starts a started item over; nil when there is no resume point.
    @MainActor static func playFromBeginning(_ item: Item, model: AppModel, source: String) -> DetailAction? {
        guard item.type.isPlayable, item.userData?.resumePosition != nil else { return nil }
        return DetailAction(title: "Play from Beginning", symbol: "arrow.counterclockwise") { model.play(item, from: 0, source: source) }
    }
}
