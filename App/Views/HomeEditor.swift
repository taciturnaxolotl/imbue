import ServerKit
import SwiftUI

/// Shows, hides and reorders the rows on Home.
struct HomeEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let libraries: [Item]

    var body: some View {
        @Bindable var model = model
        let ids = libraries.map(HomeLayout.key)
        List {
            PageHeader("Home Screen").listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section {
                ForEach(model.homeLayout.rows(libraries: ids), id: \.self) { row in
                    Toggle(title(row), isOn: Binding {
                        !model.homeLayout.hidden.contains(row)
                    } set: { shown in
                        if shown { model.homeLayout.hidden.remove(row) } else { model.homeLayout.hidden.insert(row) }
                    })
                }
                .onMove { from, to in
                    var rows = model.homeLayout.rows(libraries: ids)
                    rows.move(fromOffsets: from, toOffset: to)
                    // Rows for libraries not listed right now (offline) keep their place in the saved order.
                    model.homeLayout.order = rows + model.homeLayout.order.filter { !rows.contains($0) }
                }
            } footer: {
                #if os(iOS)
                Text("Drag to reorder.")
                #endif
            }
            Section {
                Button("Reset to Default") { model.homeLayout = HomeLayout() }
                    .disabled(model.homeLayout == HomeLayout())
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        #endif
        .pageTitle("Home Screen")
        .imbueScreen()
    }

    private func title(_ row: HomeLayout.Row) -> String {
        switch row {
        case .continueWatching: "Continue Watching"
        case .downloads: "Downloads"
        case .nextUp: "Next Up"
        case .favorites: "Favorites"
        case .latest(let key): "Latest \(libraries.first { HomeLayout.key($0) == key }.map(model.libraryName) ?? "")"
        }
    }
}
