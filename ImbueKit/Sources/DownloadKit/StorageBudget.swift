import Foundation
import ServerKit

/// How much downloads may take.
public enum StorageLimit: Codable, Sendable, Hashable {
    /// Keep a tenth of the device, and at least 5 GB, free.
    case automatic
    /// Fill the device if need be.
    case unlimited
    case gigabytes(Int)

    static let minimumReserve: Int64 = 5_000_000_000

    /// The free space `automatic` keeps on a volume of `capacity` bytes.
    static func reserve(capacity: Int64?) -> Int64 { max((capacity ?? 0) / 10, minimumReserve) }

    /// The setting as saved before `automatic` existed: bytes, absent for no limit.
    init(legacyBytes: Int64?) {
        self = legacyBytes.map { .gigabytes(max(1, Int((Double($0) / 1e9).rounded()))) } ?? .unlimited
    }
}

/// What downloads may still take: the limit, the space on the device, and what is here or on its way.
struct StorageBudget {
    let limit: StorageLimit
    /// Free bytes on the volume, nil when it can't be told.
    let available: Int64?
    /// The volume's size.
    let capacity: Int64?
    let downloads: [Download]

    var used: Int64 { downloads.reduce(0) { $0 + $1.bytesHere } }

    /// Bytes the downloads not yet finished will still add.
    var pending: Int64 { downloads.reduce(0) { $0 + $1.remainingBytes } }

    /// The most downloads may take in all: the limit, never past the device, and short of the reserve when automatic.
    var effectiveLimit: Int64? {
        let device = available.map { used + $0 }
        switch limit {
        case .unlimited: return device
        case .automatic: return device.map { $0 - StorageLimit.reserve(capacity: capacity) }
        case .gigabytes(let count):
            let cap = Int64(count) * 1_000_000_000
            return device.map { min($0, cap) } ?? cap
        }
    }

    /// The watched downloads to delete, oldest first and none of `kept`, for `needed` more bytes to fit; nil when deleting
    /// all of them isn't enough.
    func evictions(for needed: Int64, keeping kept: [Item.ID?] = []) -> [Item.ID]? {
        guard let limit = effectiveLimit else { return [] }
        var used = used
        var evicted: [Item.ID] = []
        for download in downloads.filter({ $0.isWatched && $0.state == .completed && !kept.contains($0.id) }).sorted(by: { $0.addedAt < $1.addedAt }) where used + needed > limit {
            used -= download.bytesOnDisk
            evicted.append(download.id)
        }
        return used + needed <= limit ? evicted : nil
    }

    /// Whether `bytes` more fit beside everything already here or on its way, deleting watched downloads if need be.
    func fits(_ bytes: Int64) -> Bool { evictions(for: bytes + pending) != nil }
}
