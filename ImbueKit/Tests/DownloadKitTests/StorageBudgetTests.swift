import Foundation
import ServerKit
import Testing
@testable import DownloadKit

@Suite struct StorageBudgetTests {
    static let gb: Int64 = 1_000_000_000

    func download(_ id: String, bytes: Int64, watched: Bool = false, state: Download.State = .completed, added: TimeInterval = 0) -> Download {
        var item = Item(id: id, name: id, type: .movie)
        item.runTimeTicks = 3600 * 10_000_000
        if watched { item.userData = UserData(played: true) }
        var download = Download(item: item, quality: .medium, audio: nil, burnInSubtitle: nil, addedAt: Date(timeIntervalSince1970: added))
        download.bytesOnDisk = bytes
        download.state = state
        return download
    }

    @Test func automaticKeepsATenthOfTheDeviceOrFiveGigabytesFree() {
        let downloads = [download("a", bytes: 10 * Self.gb)]
        let big = StorageBudget(limit: .automatic, available: 100 * Self.gb, capacity: 500 * Self.gb, downloads: downloads)
        #expect(big.effectiveLimit == 60 * Self.gb)
        let small = StorageBudget(limit: .automatic, available: 20 * Self.gb, capacity: 32 * Self.gb, downloads: downloads)
        #expect(small.effectiveLimit == 25 * Self.gb)
    }

    @Test func aSetLimitStopsAtTheDeviceAndNoLimitIsTheDevice() {
        let downloads = [download("a", bytes: 10 * Self.gb)]
        #expect(StorageBudget(limit: .gigabytes(25), available: 100 * Self.gb, capacity: nil, downloads: downloads).effectiveLimit == 25 * Self.gb)
        #expect(StorageBudget(limit: .gigabytes(25), available: 5 * Self.gb, capacity: nil, downloads: downloads).effectiveLimit == 15 * Self.gb)
        #expect(StorageBudget(limit: .gigabytes(25), available: nil, capacity: nil, downloads: downloads).effectiveLimit == 25 * Self.gb)
        #expect(StorageBudget(limit: .unlimited, available: 5 * Self.gb, capacity: nil, downloads: downloads).effectiveLimit == 15 * Self.gb)
        #expect(StorageBudget(limit: .unlimited, available: nil, capacity: nil, downloads: downloads).effectiveLimit == nil)
    }

    @Test func fitsCountsWhatIsOnItsWayAndEvictsOldestWatchedFirst() {
        // 4 GB here, a medium hour (about 1.4 GB) queued, against a 10 GB limit.
        let downloads = [
            download("old", bytes: 2 * Self.gb, watched: true, added: 1),
            download("new", bytes: 1 * Self.gb, watched: true, added: 2),
            download("kept", bytes: 1 * Self.gb),
            download("queued", bytes: 0, state: .queued),
        ]
        let budget = StorageBudget(limit: .gigabytes(10), available: nil, capacity: nil, downloads: downloads)
        #expect(budget.pending == downloads[3].expectedBytes)
        #expect(budget.evictions(for: 6 * Self.gb) == [])
        #expect(budget.evictions(for: 7 * Self.gb) == ["old"])
        #expect(budget.evictions(for: 9 * Self.gb) == ["old", "new"])
        #expect(budget.evictions(for: 9 * Self.gb + 1) == nil)
        #expect(budget.fits(9 * Self.gb - budget.pending))
        #expect(!budget.fits(9 * Self.gb - budget.pending + 1))
    }

    @Test func migratesTheOldByteLimit() throws {
        let defaults = try #require(UserDefaults(suiteName: "StorageLimitMigration"))
        defer { defaults.removePersistentDomain(forName: "StorageLimitMigration") }
        func load(_ json: String) -> DownloadSettings {
            defaults.set(Data(json.utf8), forKey: DownloadSettings.defaultsKey)
            return DownloadSettings.load(from: defaults)
        }
        #expect(load(#"{"quality":"travel","storageLimit":25000000000}"#).storageLimit == .gigabytes(25))
        #expect(load(#"{"quality":"travel","storageLimit":1000}"#).storageLimit == .gigabytes(1))
        #expect(load(#"{"quality":"travel"}"#).storageLimit == .unlimited)
        #expect(load(#"{"quality":"travel"}"#).quality == .travel)

        for limit in [StorageLimit.automatic, .unlimited, .gigabytes(50)] {
            var settings = DownloadSettings()
            settings.storageLimit = limit
            settings.save(to: defaults)
            #expect(DownloadSettings.load(from: defaults).storageLimit == limit)
        }
        defaults.removeObject(forKey: DownloadSettings.defaultsKey)
        #expect(DownloadSettings.load(from: defaults).storageLimit == .automatic)
    }
}
