import PicoVimPresentation
import Testing

struct FrameTimesTests {
    @Test func keepsRecentDrawsAndSummarisesThem() {
        var times = FrameTimes()
        #expect(times.latest == nil && times.percentile(0.5) == nil && times.framesPerSecond == 0)
        for index in 0..<300 {
            // 1 ms draws, with every tenth taking 10 ms, sixty a second.
            times.record(index % 10 == 9 ? 0.010 : 0.001, at: Double(index) / 60)
        }
        #expect(times.durations.count == FrameTimes.capacity)
        #expect(times.latest == 0.010)
        #expect(times.percentile(0.5) == 0.001)
        #expect(times.percentile(0.95) == 0.010)
        #expect(times.framesPerSecond == 60)
    }
}
