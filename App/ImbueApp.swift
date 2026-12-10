import PlayerKit
import ServerKit
import SwiftUI

@main
struct ImbueApp: App {
    @State private var model = AppModel()

    init() {
        EngineLogFile.install()
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let client = model.client {
                    RootTabs().environment(\.client, client)
                } else {
                    LoginView()
                }
            }
            .environment(model)
            .preferredColorScheme(.dark)
            .tint(.imbueAccent)
            .background { PlayerHost(engine: model.player.engine).environment(model) }
            .alert("Can't play", isPresented: model.playbackErrorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.player.error ?? "")
            }
        }
    }
}

struct RootTabs: View {
    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { NavigationStack { HomeView() } }
            Tab("Search", systemImage: "magnifyingglass") { NavigationStack { SearchView() } }
            Tab("Settings", systemImage: "gear") { NavigationStack { SettingsView() } }
        }
    }
}
