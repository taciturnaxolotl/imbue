import DownloadKit
import SwiftUI

/// The device's storage as one bar, like Settings' iPhone Storage: imbue's downloads, everything else, and what is free.
struct StorageBar: View {
    @Environment(AppModel.self) private var model
    @State private var volume: Volume?

    private struct Volume: Equatable {
        let total: Int64
        let free: Int64
    }

    var body: some View {
        let downloads = model.downloads
        VStack(alignment: .leading, spacing: 8) {
            if let volume {
                let mine = min(downloads.totalBytes, volume.total)
                let other = max(0, volume.total - volume.free - mine)
                GeometryReader { geometry in
                    let scale = geometry.size.width / CGFloat(max(volume.total, 1))
                    HStack(spacing: 2) {
                        Segment(color: .imbueAccent, width: CGFloat(mine) * scale)
                        Segment(color: .imbueSecondary.opacity(0.6), width: CGFloat(other) * scale)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 12)
                .background(Color.imbueFill, in: .capsule)
                .clipShape(.capsule)
                Text("\(formatBytes(downloads.totalBytes)) downloads · \(formatBytes(volume.free)) free")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            } else {
                Text("\(formatBytes(downloads.totalBytes)) downloads").font(.subheadline.weight(.medium)).foregroundStyle(.white)
            }
            if let limit = downloads.effectiveLimit {
                Text("Downloads can use up to \(formatBytes(max(0, limit)))")
                    .font(.footnote)
                    .foregroundStyle(Color.imbueSecondary)
            }
        }
        .task(id: downloads.totalBytes) { volume = Self.measure(free: downloads.availableCapacity) }
    }

    /// The volume downloads live on, read when what they take changes rather than on every redraw.
    private static func measure(free: Int64?) -> Volume? {
        let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeTotalCapacityKey])
        guard let total = values?.volumeTotalCapacity, let free else { return nil }
        return Volume(total: Int64(total), free: free)
    }
}

private struct Segment: View {
    let color: Color
    let width: CGFloat

    var body: some View {
        // Anything on disk gets a sliver, so a small download still shows.
        color.frame(width: width > 0 ? max(width, 3) : 0)
    }
}
