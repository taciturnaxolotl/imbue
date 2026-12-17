import DownloadKit
import SwiftUI

/// The default quality, when and how much to download, and clearing it all out.
struct DownloadSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingRemoval = false
    private let limits = [5, 10, 25, 50, 100]

    var body: some View {
        @Bindable var downloads = model.downloads
        Section {
            Picker("Quality", selection: $downloads.settings.quality) {
                ForEach(DownloadQuality.allCases) { quality in
                    // tvOS shows the chosen option's whole label as the row's value, so there it's the name alone.
                    if Platform.isTV {
                        Text(quality.title).tag(quality)
                    } else {
                        VStack(alignment: .leading) {
                            Text(quality.title)
                            Text(quality.summary).font(.caption).foregroundStyle(Color.imbueSecondary)
                        }
                        .tag(quality)
                    }
                }
            }
            .pickerStyle(.navigationLink)
            #if os(iOS)
            Toggle("Download over cellular", isOn: $downloads.settings.allowsCellular)
            #endif
            Picker("Storage limit", selection: $downloads.settings.storageLimit) {
                Text("Automatic").tag(StorageLimit.automatic)
                Text("Unlimited").tag(StorageLimit.unlimited)
                ForEach(sizes(including: downloads.settings.storageLimit), id: \.self) { Text("\($0) GB").tag(StorageLimit.gigabytes($0)) }
            }
            Picker("Episodes to keep", selection: $downloads.settings.keptEpisodes) {
                ForEach([1, 2, 3, 5, 10], id: \.self) { Text("\($0)").tag($0) }
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("A smaller quality fetches the original instead when that is no bigger. Automatic keeps a tenth of the device, and at least 5 GB, free. At the limit, watched downloads are removed to make room. Shows set to keep episodes downloaded hold this many unwatched ones.")
        }
        Section {
            // A TV row is taller than its text, so the bar gets room to sit inside it rather than on its edge.
            StorageBar().padding(.vertical, Platform.isTV ? 14 : 0)
            NavigationLink("Manage Downloads", value: Shelf.downloads)
            Button(role: .destructive) { confirmingRemoval = true } label: { DestructiveLabel("Remove All Downloads") }
                .disabled(downloads.downloads.isEmpty)
                .confirmationDialog("Remove all downloads?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                    Button("Remove All", role: .destructive) { downloads.removeAll() }
                } message: {
                    Text("Shows stop keeping episodes downloaded too.")
                }
        }
    }

    /// The offered sizes, and a size saved before they were offered.
    private func sizes(including limit: StorageLimit) -> [Int] {
        guard case .gigabytes(let saved) = limit, !limits.contains(saved) else { return limits }
        return (limits + [saved]).sorted()
    }
}
