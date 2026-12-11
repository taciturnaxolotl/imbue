import Foundation
import Testing
@testable import DownloadKit

@Suite struct TransferMeterTests {
    let start = Date(timeIntervalSince1970: 1000)

    @Test func smoothsOverAFewSecondsAndAveragesOverAMinute() {
        var meter = TransferMeter()
        meter.record(0, at: start)
        #expect(meter.speed(at: start) == nil)
        meter.record(1_000_000, at: start + 1)
        #expect(meter.speed(at: start + 1) == 1_000_000)
        #expect(meter.average == 1_000_000)
        // Doubling the rate moves the 5 s average a fifth of the way there in a second, the minute's far less.
        meter.record(3_000_000, at: start + 2)
        let speed = try! #require(meter.speed(at: start + 2))
        #expect(abs(speed - (1_000_000 + 1_000_000 * (1 - exp(-1.0 / 5)))) < 1)
        #expect(meter.average! < speed)
    }

    @Test func goesQuietWhileNothingArrivesButKeepsTheAverage() {
        var meter = TransferMeter()
        meter.record(0, at: start)
        meter.record(1_000_000, at: start + 1)
        meter.record(1_000_000, at: start + 4)
        #expect(meter.speed(at: start + 4) == nil)
        let average = try! #require(meter.average)
        #expect(average > 0 && average < 1_000_000)
    }

    @Test func startsOverWhenTheCountDrops() {
        var meter = TransferMeter()
        meter.record(5_000_000, at: start)
        meter.record(0, at: start + 1)
        meter.record(500_000, at: start + 2)
        #expect(meter.speed(at: start + 2) == 500_000)
    }
}
