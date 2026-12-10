import PlayerKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            if let session = model.client?.session {
                Section("Account") {
                    LabeledContent("Server", value: session.serverName)
                    LabeledContent("User", value: session.user.name)
                    Button("Sign out", role: .destructive) { model.signOut() }
                }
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
                Toggle("Show playback diagnostics", isOn: $model.settings.showsDiagnostics)
            }
            Section("About") {
                NavigationLink("Acknowledgements") { Acknowledgements() }
            }
        }
        .navigationTitle("Settings")
    }
}

private struct Acknowledgements: View {
    private let notices: [(String, String, String)] = [
        ("AetherEngine 7.80", "LGPL-3.0 with App Store exception", "https://github.com/superuser404notfound/AetherEngine/tree/7.80.0"),
        ("FFmpeg (FFmpegBuild 4.1)", "LGPL-2.1-or-later, dynamically linked", "https://github.com/superuser404notfound/FFmpegBuild/tree/4.1.0"),
        ("dav1d", "BSD-2-Clause", "https://code.videolan.org/videolan/dav1d"),
        ("zimg", "WTFPL", "https://github.com/sekrit-twc/zimg"),
        ("libzvbi", "LGPL-2.0-or-later", "https://github.com/zapping-vbi/zvbi"),
        ("dolby_vision (libdovi), © quietvoid", "MIT", "https://github.com/quietvoid/dovi_tool"),
        ("Anime4K, © 2019-2021 bloc97", "MIT", "https://github.com/bloc97/Anime4K"),
    ]

    var body: some View {
        List {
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
        .navigationTitle("Acknowledgements")
    }
}
