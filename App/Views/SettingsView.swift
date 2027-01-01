import PlayerKit
import ServerKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            AccountSection()
            OtherAccountsSection()
            Section {
                Picker("Streaming quality", selection: $model.settings.streamingQuality) {
                    Text("Auto").tag(StreamingQuality.auto)
                    Text("Original").tag(StreamingQuality.original)
                    ForEach([40, 20, 10, 4, 2], id: \.self) { Text("\($0) Mb/s").tag(StreamingQuality.capped(megabits: $0)) }
                }
            } header: {
                Text("Network")
            } footer: {
                Text("Auto plays the original file when your connection can carry it, and asks the server for a smaller version when it can't. A cap always transcodes files above it.")
            }
            Section {
                Toggle("Lossless surround", isOn: $model.settings.losslessAudio)
            } header: {
                Text("Audio")
            } footer: {
                Text("Sends TrueHD and DTS-HD as lossless multichannel PCM instead of Dolby Digital Plus. Your receiver or TV must accept multichannel PCM.")
            }
            Section {
                Toggle("Convert Dolby Vision Profile 7", isOn: $model.settings.convertDolbyVisionProfile7)
            } header: {
                Text("Video")
            } footer: {
                Text("Plays Blu-ray Dolby Vision as Profile 8.1. Off shows the HDR10 base layer.")
            }
            Section("Subtitles") {
                Picker("Size", selection: $model.settings.subtitleScale) {
                    ForEach([0.75, 1, 1.25, 1.5], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
                Picker("Picture subtitles in HDR", selection: $model.settings.hdrBitmapSubtitleOpacity) {
                    ForEach([0.6, 0.7, 0.8, 0.9, 1], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
            }
            Section {
                Picker("Intros and credits", selection: $model.settings.segmentSkipping) {
                    Text("Show Skip button").tag(PlayerSettings.SegmentSkipping.ask)
                    Text("Skip automatically").tag(PlayerSettings.SegmentSkipping.automatic)
                    Text("Don't skip").tag(PlayerSettings.SegmentSkipping.never)
                }
            } header: {
                Text("Skipping")
            } footer: {
                Text("Needs a server that marks intros, recaps and credits, for example with the Intro Skipper plugin. Automatic skipping skips each one once, and not when you go back into it.")
            }
            DownloadSettingsSection()
            Section {
                Toggle("Show playback diagnostics", isOn: $model.settings.showsDiagnostics)
            }
            Section {
                NavigationLink("Home Screen") {
                    Loader { try await model.home(from: $0).latest.map(\.library) } content: { HomeEditor(libraries: $0) }
                }
            }
            Section("About") {
                NavigationLink("Acknowledgements") { Acknowledgements() }
            }
        }
        .tabTitle("Settings")
        .imbueScreen()
        .itemDestinations()
    }
}

private struct Acknowledgements: View {
    private let notices: [(String, String, String)] = [
        ("AetherEngine 8.1.0", "LGPL-3.0 with App Store exception", "https://github.com/superuser404notfound/AetherEngine/tree/8.1.0"),
        ("FFmpeg (FFmpegBuild 4.5.0)", "LGPL-2.1-or-later, dynamically linked", "https://github.com/superuser404notfound/FFmpegBuild/tree/4.5.0"),
        ("dav1d", "BSD-2-Clause", "https://code.videolan.org/videolan/dav1d"),
        ("zimg", "WTFPL", "https://github.com/sekrit-twc/zimg"),
        ("libzvbi", "LGPL-2.0-or-later", "https://github.com/zapping-vbi/zvbi"),
        ("dolby_vision (libdovi), © quietvoid", "MIT", "https://github.com/quietvoid/dovi_tool"),
        ("Anime4K, © 2019-2021 bloc97", "MIT", "https://github.com/bloc97/Anime4K"),
    ]

    var body: some View {
        List {
            PageHeader("Acknowledgements").listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section {
                ForEach(notices, id: \.0) { name, license, url in
                    Link(destination: URL(string: url)!) {
                        VStack(alignment: .leading) {
                            Text(name)
                            Text(license).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("imbue is MIT licensed. Dolby, Dolby Vision and Dolby Atmos are trademarks of Dolby Laboratories; DTS and DTS:X are trademarks of DTS, Inc. imbue is not certified by or affiliated with either.")
            }
        }
        .pageTitle("Acknowledgements")
        .imbueScreen()
    }
}
