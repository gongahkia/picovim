import AppKit
import PicoVimPresentation

/// View ▸ Show Frame Times: the grid's recent draw times on the CPU, as
/// text and as bars against the display's refresh interval. Clicks pass
/// through to the editor.
final class FrameTimeOverlay: NSView {
    static let size = CGSize(width: 280, height: 96)
    private var times = FrameTimes()
    private var budget = 1.0 / 60

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ times: FrameTimes, refresh: Int) {
        self.times = times
        budget = 1 / Double(max(refresh, 1))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        func ms(_ value: Double?) -> String { value.map { String(format: "%.1f", $0 * 1000) } ?? "–" }
        let text =
            "Draw \(ms(times.latest)) ms · median \(ms(times.percentile(0.5))) · p95 \(ms(times.percentile(0.95)))\n"
            + "\(times.framesPerSecond) draws/s · budget \(ms(budget)) ms per frame"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.white,
        ]
        (text as NSString).draw(at: CGPoint(x: 10, y: 8), withAttributes: attributes)
        // Bars: green within a frame's budget, orange within two, red beyond.
        let graph = CGRect(x: 10, y: 44, width: bounds.width - 20, height: bounds.height - 52)
        let ceiling = max(budget * 2, times.durations.max() ?? 0)
        let width = graph.width / CGFloat(FrameTimes.capacity)
        for (index, duration) in times.durations.enumerated() {
            let height = max(1, graph.height * CGFloat(duration / ceiling))
            let color: NSColor =
                duration <= budget ? .systemGreen : duration <= budget * 2 ? .systemOrange : .systemRed
            color.setFill()
            CGRect(
                x: graph.minX + CGFloat(index + FrameTimes.capacity - times.durations.count) * width,
                y: graph.maxY - height, width: max(1, width - 0.5), height: height
            ).fill()
        }
        let line = graph.maxY - graph.height * CGFloat(budget / ceiling)
        NSColor.white.withAlphaComponent(0.5).setFill()
        CGRect(x: graph.minX, y: line, width: graph.width, height: 1).fill()
    }
}
