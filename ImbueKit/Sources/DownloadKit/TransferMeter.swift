import Foundation

/// A transfer's speed from samples of its byte count: smoothed over a few seconds to show, and over a minute for the
/// time left, since a transcode's segments arrive in bursts between waits for the server.
struct TransferMeter {
    static let window: TimeInterval = 5
    static let longWindow: TimeInterval = 60
    /// No new bytes for this long counts as not transferring.
    static let idleAfter: TimeInterval = 2

    private var last: (bytes: Int64, at: Date)?
    private var lastMoved: Date?
    private var smoothed: Double?
    private(set) var average: Double?

    /// Bytes per second over the last few seconds; nil while nothing arrives.
    func speed(at now: Date) -> Double? {
        guard let lastMoved, now.timeIntervalSince(lastMoved) < Self.idleAfter else { return nil }
        return smoothed
    }

    mutating func record(_ bytes: Int64, at now: Date) {
        defer { last = (bytes, now) }
        guard let last, bytes >= last.bytes else { return }
        let elapsed = now.timeIntervalSince(last.at)
        guard elapsed > 0 else { return }
        let rate = Double(bytes - last.bytes) / elapsed
        if bytes > last.bytes { lastMoved = now }
        smoothed = Self.blend(smoothed, rate, elapsed, Self.window)
        average = Self.blend(average, rate, elapsed, Self.longWindow)
    }

    /// An exponential moving average with time constant `window`, which starts at the first rate.
    private static func blend(_ average: Double?, _ rate: Double, _ elapsed: TimeInterval, _ window: TimeInterval) -> Double {
        guard let average else { return rate }
        return average + (rate - average) * (1 - exp(-elapsed / window))
    }
}
