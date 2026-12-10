import PlayerKit
import ServerKit
import SwiftUI

@main
struct ImbueApp: App {
    @State private var model = AppModel()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if model.client != nil {
                    RootTabs()
                } else {
                    LoginView()
                }
            }
            .environment(model)
            .preferredColorScheme(.dark)
            .tint(.imbueAccent)
            .onChange(of: model.player.plan == nil) { _, ended in
                if ended { model.libraryRevision += 1 }
            }
            .fullScreenCover(isPresented: model.isPlayingBinding) {
                PlayerScreen()
                    .environment(model)
            }
            .alert("Can't play", isPresented: model.playbackErrorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.playbackError ?? "")
            }
        }
    }
}

struct RootTabs: View {
    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { NavigationStack { HomeView() } }
            Tab("Libraries", systemImage: "rectangle.stack") { NavigationStack { LibrariesView() } }
            Tab("Search", systemImage: "magnifyingglass", role: .search) { NavigationStack { SearchView() } }
            Tab("Settings", systemImage: "gear") { NavigationStack { SettingsView() } }
        }
    }
}
