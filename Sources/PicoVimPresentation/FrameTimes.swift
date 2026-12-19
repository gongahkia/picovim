/// The editor's recent draw times, for the frame-time overlay: how long each
/// draw of the grid took on the CPU, newest last.
package struct FrameTimes: Sendable, Equatable {
    package static let capacity = 240
    /// Seconds each draw took, and when it ended (system uptime), oldest first.
    package private(set) var durations: [Double] = []
    private var ends: [Double] = []

    package init() {}

    package mutating func record(_ duration: Double, at end: Double) {
        durations.append(duration)
        ends.append(end)
        if durations.count > Self.capacity {
            durations.removeFirst(durations.count - Self.capacity)
            ends.removeFirst(ends.count - Self.capacity)
        }
    }

    package var latest: Double? { durations.last }

    /// The `fraction` percentile (0.5 median, 0.95) of the kept draws.
    package func percentile(_ fraction: Double) -> Double? {
        guard !durations.isEmpty else { return nil }
        let sorted = durations.sorted()
        let index = Int((Double(sorted.count - 1) * min(max(fraction, 0), 1)).rounded())
        return sorted[index]
    }

    /// Draws in the second before the last one: how often the grid redraws.
    package var framesPerSecond: Int {
        guard let last = ends.last else { return 0 }
        return ends.filter { $0 > last - 1 }.count
    }
}
