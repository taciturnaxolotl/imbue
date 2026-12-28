import AetherEngine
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
        .imbueTint()
        .background { PlayerHost(engine: model.player.engine).environment(\.playerZoom, playerZoom) }
        .alert("Can't play", isPresented: model.playbackErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.player.error ?? "")
        }
        .modifier(RemoteErrorAlert())
        #if os(iOS)
        .alert("Sign in a TV?", isPresented: signInAsked, presenting: model.pendingSignIn) { request in
            Button("Sign In") { answer(request, true) }
            Button("Cancel", role: .cancel) { answer(request, false) }
        } message: { request in
            if let session = model.client?.session {
                Text("\(request.deviceName) wants to sign in to \(session.serverName) as \(session.user.name). Its code is \(spacedCode(request.code)).")
            }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            EngineLog.emit("[imbue] scene \(phase)", category: .engine)
            guard phase == .active else { return }
            if model.isOffline { Task { await model.connectivity.check() } }
            if !Screenshots.enabled {
                model.remote.connect(model.client)
                model.remote.refresh()
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .background else { return }
            // In Picture in Picture the app keeps running, and reconnecting would land on the window's flight back.
            // The engine doesn't publish the window closing, so it's checked on until then.
            while model.player.engine.pictureInPictureActive, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { model.remote.disconnect() }
        }
    }
}

/// Says why a command to another device failed, on whichever screen is on top. `covers` marks a sheet or cover,
/// which takes over from the root.
struct RemoteErrorAlert: ViewModifier {
    @Environment(AppModel.self) private var model
    var covers = false

    func body(content: Content) -> some View {
        let remote = model.remote
        let shown = remote.error != nil && (covers || remote.coveringScreens == 0)
        content
            .alert("Couldn't reach the TV", isPresented: Binding { shown } set: { if !$0 { remote.error = nil } }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(remote.error ?? "")
            }
            .onAppear { if covers { remote.coveringScreens += 1 } }
            .onDisappear { if covers { remote.coveringScreens -= 1 } }
    }
}

#if os(iOS)
private extension AppRoot {
    /// Dismissing the alert any other way declines, so the TV isn't left waiting.
    var signInAsked: Binding<Bool> {
        Binding { model.pendingSignIn != nil } set: { shown in
            if !shown, let request = model.pendingSignIn { answer(request, false) }
        }
    }

    func answer(_ request: SignInRequest, _ approved: Bool) {
        guard model.pendingSignIn?.id == request.id else { return }
        model.pendingSignIn = nil
        request.decide(approved)
    }
}
#endif

struct RootTabs: View {
    @Environment(AppModel.self) private var model
    #if os(iOS)
    @State private var remoteSheetSessionID: String?
    #endif

    var body: some View {
        #if os(iOS)
        let activeSession = model.player.isActive ? nil : model.remote.barSession
        tabs
            .remoteBottomAccessory(session: activeSession) { session in
                remoteSheetSessionID = session.id
            }
            .sheet(isPresented: Binding(get: { remoteSheetSessionID != nil },
                                        set: { if !$0 { remoteSheetSessionID = nil } })) {
                if let id = remoteSheetSessionID {
                    RemoteSheet(initialSessionID: id)
                        .presentationDetents([.fraction(0.68), .large])
                        .presentationDragIndicator(.visible)
                        .presentationBackground(.ultraThinMaterial)
                }
            }
        #else
        tabs
        #endif
    }

    private var tabs: some View {
        TabView {
            Tab("Home", systemImage: "house") { NavigationStack { HomeView() } }
            Tab("Search", systemImage: "magnifyingglass") { NavigationStack { SearchView() } }
            Tab("Settings", systemImage: "gear") { NavigationStack { SettingsView() } }
        }
    }
}

#if os(iOS)
private extension View {
    @ViewBuilder
    func remoteBottomAccessory(session: RemoteSession?, onOpen: @escaping (RemoteSession) -> Void) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: session != nil) {
                if let session {
                    RemoteAccessory(session: session) { onOpen(session) }
                }
            }
        } else if #available(iOS 26, *) {
            if let session {
                tabViewBottomAccessory {
                    RemoteAccessory(session: session) { onOpen(session) }
                }
            } else {
                self
            }
        } else {
            overlay(alignment: .bottom) {
                if let session {
                    RemoteAccessory(session: session) { onOpen(session) }
                        .background(.ultraThinMaterial, in: .capsule)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 60)
                }
            }
        }
    }
}
#endif
