import DownloadKit
import PlayerKit
import ServerKit
import SwiftUI

@main
struct ImbueApp: App {
    @State private var model: AppModel

    init() {
        // Before the model, so the log catches the engine starting.
        EngineLogFile.install()
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            AppRoot().environment(model)
        }
        .backgroundTask(.urlSession(Downloads.sessionIdentifier)) {
            await model.downloads.handleBackgroundEvents()
        }
    }
}

private struct AppRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var playerZoom

    var body: some View {
        Group {
            if let client = model.client {
                RootTabs().environment(\.signedInClient, client)
            } else {
                LoginView()
            }
        }
        .environment(\.playerZoom, playerZoom)
        .preferredColorScheme(.dark)
        .tint(.imbueAccent)
        .background { PlayerHost(engine: model.player.engine).environment(\.playerZoom, playerZoom) }
        .alert("Can't play", isPresented: model.playbackErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.player.error ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && model.isOffline { Task { await model.connectivity.check() } }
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
