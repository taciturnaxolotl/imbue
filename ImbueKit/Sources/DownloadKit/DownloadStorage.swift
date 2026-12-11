import Foundation
import ServerKit

/// Where downloads live: a folder per item, and the index. iOS keeps them in Application Support, out of
/// backups. tvOS has no persistent app storage, so its media goes in Caches, which the system may purge;
/// the index stays in Application Support so a purged download shows as missing rather than vanishing.
struct DownloadStorage: Sendable {
    let root: URL
    let index: URL

    static let standard: DownloadStorage = {
        let support = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        #if os(tvOS)
        let media = URL.cachesDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        #else
        let media = support
        #endif
        return DownloadStorage(root: media, index: support.appending(path: "index.json"))
    }()

    func folder(_ id: Item.ID) -> URL { root.appending(path: id, directoryHint: .isDirectory) }
    func file(_ id: Item.ID, _ name: String) -> URL { folder(id).appending(path: name) }
    func resumeData(_ id: Item.ID) -> URL { file(id, "resume.data") }
    func artwork(_ id: Item.ID, _ kind: ImageKind) -> URL { file(id, kind.rawValue.lowercased() + ".jpg") }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func makeFolder(_ id: Item.ID) throws {
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        var root = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    func remove(_ id: Item.ID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Bytes the item's folder takes on disk.
    func size(_ id: Item.ID) -> Int64 {
        let files = FileManager.default.enumerator(at: folder(id), includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
    }

    /// Bytes free for things the user asked for, counting caches the system would purge to make room (not on tvOS).
    var freeBytes: Int64? {
        #if os(tvOS)
        (try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).flatMap { $0 }.map(Int64.init)
        #else
        try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        #endif
    }

    func load() -> DownloadIndex {
        guard let data = try? Data(contentsOf: index) else { return DownloadIndex() }
        return (try? JSONDecoder().decode(DownloadIndex.self, from: data)) ?? DownloadIndex()
    }

    func save(_ contents: DownloadIndex) {
        try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: index, options: .atomic)
    }
}
