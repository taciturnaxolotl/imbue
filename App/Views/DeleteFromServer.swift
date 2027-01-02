import ServerKit
import SwiftUI

extension DetailAction {
    /// Asks to delete the item from the server; nil unless the server lets this user.
    static func deleteFromServer(_ item: Item, ask: @escaping () -> Void) -> DetailAction? {
        guard item.canDelete == true else { return nil }
        // Says what goes, since an episode's card opens its whole show.
        let title = switch item.type {
        case .series: "Delete Series from Server"
        case .season: "Delete Season from Server"
        default: "Delete from Server"
        }
        return DetailAction(title: title, symbol: "xmark.bin", role: .destructive, perform: ask)
    }
}

extension View {
    /// Confirms deleting `item` from the server, then leaves its page, or says why it couldn't.
    func confirmsDeletion(of item: Item, isPresented: Binding<Bool>) -> some View {
        modifier(DeletionAlert(item: item, isPresented: isPresented))
    }
}

private struct DeletionAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.client) private var client
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @Binding var isPresented: Bool
    @State private var error: (any Error)?

    func body(content: Content) -> some View {
        let name = [item.seriesName, item.name, item.yearText].compactMap { $0 }.joined(separator: ", ")
        let episodes = item.recursiveItemCount.flatMap { item.type.isTV && $0 > 0 ? episodesText($0) : nil }
        content
            .alert("Delete \(name)?", isPresented: $isPresented) {
                Button(episodes.map { "Delete \($0.capitalized)" } ?? "Delete", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes \(episodes ?? "its files") from \(client.session.serverName) for everyone. It can't be undone.")
            }
            .alert("Couldn't delete", isPresented: Binding { error != nil } set: { if !$0 { error = nil } },
                   presenting: error) { _ in } message: { Text($0.localizedDescription) }
    }

    private func delete() {
        Task {
            do {
                try await model.delete(item, from: client)
                dismiss()
            } catch {
                self.error = error
            }
        }
    }
}
