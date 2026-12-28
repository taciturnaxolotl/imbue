import Foundation
import ServerKit

/// Where downloads live: a folder per item, and the index. iOS keeps them in Application Support, out of
/// backups. tvOS has no persistent app storage, so its media goes in Caches, which the system may purge;
/// the index stays in Application Support so a purged download shows as missing rather than vanishing.
struct DownloadStorage: Sendable {
    /// The space on a volume.
    struct Volume: Sendable {
        /// Bytes free for things the user asked for, counting caches the system would purge to make room (not on tvOS).
        var available: Int64?
        var capacity: Int64?

        static func measure() -> Volume {
            #if os(tvOS)
            let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            let available = values?.volumeAvailableCapacity.map(Int64.init)
            #else
            let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            let available = values?.volumeAvailableCapacityForImportantUsage
            #endif
            return Volume(available: available, capacity: values?.volumeTotalCapacity.map(Int64.init))
        }
    }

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

    func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// How the volume downloads live on stands, read afresh each time.
    var volume: @Sendable () -> Volume = Volume.measure

    /// Nil when there is an index that can't be read now. One that makes no sense is set aside, not overwritten.
    func load() -> DownloadIndex? {
        guard exists(index) else { return DownloadIndex() }
        guard let data = try? Data(contentsOf: index) else { return nil }
        if let contents = try? JSONDecoder().decode(DownloadIndex.self, from: data) { return contents }
        let aside = index.deletingPathExtension().appendingPathExtension("unreadable.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: index, to: aside)
        return DownloadIndex()
    }

    func save(_ contents: DownloadIndex) {
        try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(contents).write(to: index, options: .atomic)
    }
}
